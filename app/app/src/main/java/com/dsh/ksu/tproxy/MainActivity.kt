package com.dsh.ksu.tproxy

import android.content.Context
import android.content.pm.ApplicationInfo
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.SizeTransform
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.tween
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.state.ToggleableState
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.github.suqi8.coui.kmp.basic.Button
import io.github.suqi8.coui.kmp.basic.Card
import io.github.suqi8.coui.kmp.basic.CardListGroup
import io.github.suqi8.coui.kmp.basic.Checkbox
import io.github.suqi8.coui.kmp.basic.Scaffold
import io.github.suqi8.coui.kmp.basic.Text
import io.github.suqi8.coui.kmp.basic.TextField
import io.github.suqi8.coui.kmp.basic.TopAppBar
import io.github.suqi8.coui.kmp.preference.ArrowPreference
import io.github.suqi8.coui.kmp.preference.PreferenceCategory
import io.github.suqi8.coui.kmp.preference.SwitchPreference
import io.github.suqi8.coui.kmp.theme.COUITheme
import io.github.suqi8.coui.kmp.theme.ColorSchemeMode
import io.github.suqi8.coui.kmp.theme.ThemeController
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.URLEncoder
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

internal const val CTRL = "/data/adb/modules/ksu-tproxy/scripts/tproxy.sh"
private const val LOG_PATH = "/data/adb/ksu-tproxy/tproxy.log"
private const val CTRL_API = "http://127.0.0.1:19097"
private const val NODE_TEST_URL = "https://cp.cloudflare.com/generate_204"
private const val NODE_TEST_TIMEOUT_MS = 2000
private const val NODE_TEST_CONCURRENCY = 6

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent {
            val controller = remember { ThemeController(ColorSchemeMode.System) }
            val darkTheme = when (controller.colorSchemeMode) {
                ColorSchemeMode.Light, ColorSchemeMode.MonetLight -> false
                ColorSchemeMode.Dark, ColorSchemeMode.MonetDark -> true
                else -> controller.isDark ?: isSystemInDarkTheme()
            }
            DisposableEffect(darkTheme) {
                enableEdgeToEdge(
                    statusBarStyle = SystemBarStyle.auto(Color.TRANSPARENT, Color.TRANSPARENT) { darkTheme },
                    navigationBarStyle = SystemBarStyle.auto(Color.TRANSPARENT, Color.TRANSPARENT) { darkTheme },
                )
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    window.isNavigationBarContrastEnforced = false
                }
                onDispose {}
            }
            COUITheme(controller = controller) {
                ProxyScreen()
            }
        }
    }

    override fun onResume() {
        super.onResume()
        // Rebind/refresh the quick-settings tile whenever the control app is opened.
        ProxyTileService.requestUpdate(this)
    }
}

private data class AppEntry(
    val packageName: String,
    val uid: String,
    val label: String,
) {
    val key: String get() = "$packageName|$uid"
}

private object AppListCache {
    @Volatile
    var apps: List<AppEntry>? = null
    @Volatile
    var includeSystem: Boolean = false
    val labels = ConcurrentHashMap<String, String>()
}

private fun parseAppFilter(raw: String): Pair<String, Map<String, String>> {
    val line = raw.lineSequence().map { it.trim() }
        .lastOrNull { it.startsWith("{") && it.endsWith("}") }
        ?: return "off" to emptyMap()
    val json = JSONObject(line)
    val mode = json.optString("mode", "off")
    val selected = LinkedHashMap<String, String>()
    val apps = json.optJSONArray("apps")
    if (apps != null) {
        for (i in 0 until apps.length()) {
            val parts = apps.optString(i).split("|", limit = 2)
            if (parts.size == 2 && parts[0].isNotBlank() && parts[1].all { it.isDigit() }) {
                selected["${parts[0]}|${parts[1]}"] = parts[1]
            }
        }
    }
    return mode to selected
}

private fun loadInstalledAppEntries(context: Context, includeSystem: Boolean): List<AppEntry> {
    AppListCache.apps?.let { if (AppListCache.includeSystem == includeSystem) return it }
    val result = ArrayList<AppEntry>()
    val (code, out) = RootShell.exec(
        "/system/bin/pm list packages " + (if (includeSystem) "" else "-3 ") + "-U",
        25,
    )
    if (code == 0) {
        val seen = HashSet<String>()
        val pattern = Regex("^package:(\\S+)\\s+uid:(\\S+)")
        for (line in out.lineSequence()) {
            val m = pattern.find(line.trim()) ?: continue
            val pkg = m.groupValues[1]
            for (uidPart in m.groupValues[2].split(',')) {
                if (uidPart.isEmpty() || !uidPart.all { it.isDigit() }) continue
                val uid = uidPart.toLongOrNull() ?: continue
                if (uid <= 0L) continue
                val key = "$pkg|$uidPart"
                if (seen.add(key)) result.add(AppEntry(pkg, uidPart, pkg))
            }
        }
    } else {
        try {
            val pm = context.packageManager
            for (app in pm.getInstalledApplications(0)) {
                if (!includeSystem && app.flags and ApplicationInfo.FLAG_SYSTEM != 0) continue
                if (app.uid <= 0) continue
                result.add(AppEntry(app.packageName, app.uid.toString(), app.packageName))
            }
        } catch (_: Exception) {
        }
    }
    result.sortWith(compareBy<AppEntry> { it.packageName }.thenBy { it.uid.toLongOrNull() ?: 0L })
    AppListCache.includeSystem = includeSystem
    AppListCache.apps = result
    return result
}

@Composable
private fun AppFilterScreen(onBack: () -> Unit) {
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    var mode by remember { mutableStateOf("off") }
    var apps by remember { mutableStateOf<List<AppEntry>>(emptyList()) }
    val selected = remember { mutableStateMapOf<String, String>() }
    var query by remember { mutableStateOf("") }
    var showSystem by rememberSaveable { mutableStateOf(false) }
    var loading by remember { mutableStateOf(true) }
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf("") }

    fun loadData(forceApps: Boolean = false) {
        if (busy) return
        scope.launch {
            loading = true
            message = ""
            val filter = withContext(Dispatchers.IO) {
                val (code, out) = RootShell.exec("/system/bin/sh $CTRL get-app-filter", 25)
                if (code == 0) parseAppFilter(out) else "off" to emptyMap()
            }
            mode = filter.first
            selected.clear()
            selected.putAll(filter.second)
            val cached = AppListCache.apps
            if (!forceApps && cached != null && AppListCache.includeSystem == showSystem) {
                apps = cached
                loading = false
                return@launch
            }
            if (forceApps) AppListCache.apps = null
            val installed = withContext(Dispatchers.IO) { loadInstalledAppEntries(context, showSystem) }
            apps = installed
            loading = false
        }
    }

    fun reloadAppsForSystem(includeSystem: Boolean) {
        if (busy || loading) return
        loading = true
        message = ""
        AppListCache.apps = null
        scope.launch {
            try {
                apps = withContext(Dispatchers.IO) { loadInstalledAppEntries(context, includeSystem) }
            } finally {
                loading = false
            }
        }
    }

    fun save() {
        if (busy) return
        val targetMode = if (selected.isEmpty()) "off" else mode
        val lines = selected.keys.joinToString("\n")
        val cmd = "cat > /data/adb/ksu-tproxy/apps_selected.tmp <<'__KSU_APP_LIST__'\n$lines\n__KSU_APP_LIST__\n/system/bin/sh $CTRL set-app-filter $targetMode"
        busy = true
        message = "保存中…"
        scope.launch {
            val (code, out) = withContext(Dispatchers.IO) { RootShell.exec(cmd, 40) }
            if (code == 0) {
                message = out.lineSequence().map { it.trim() }
                    .lastOrNull { it.isNotBlank() }?.removePrefix("OK ") ?: "已保存"
                val filter = withContext(Dispatchers.IO) {
                    val (c, o) = RootShell.exec("/system/bin/sh $CTRL get-app-filter", 25)
                    if (c == 0) parseAppFilter(o) else mode to selected.toMap()
                }
                mode = filter.first
                selected.clear()
                selected.putAll(filter.second)
            } else {
                message = out.lineSequence().map { it.trim() }
                    .lastOrNull { it.isNotBlank() } ?: "保存失败（$code）"
            }
            busy = false
        }
    }

    LaunchedEffect(Unit) {
        if (AppListCache.apps == null) delay(450)
        loadData()
    }
    BackHandler(onBack = onBack)

    val filtered = remember(apps, query) {
        val q = query.trim().lowercase()
        if (q.isEmpty()) apps else apps.filter {
            (AppListCache.labels[it.packageName] ?: it.label).lowercase().contains(q) ||
                it.packageName.lowercase().contains(q) ||
                it.uid.contains(q)
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = "应用代理",
                subtitle = "黑名单 · 白名单 · 跟随订阅",
            )
        },
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .padding(horizontal = 16.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Button(onClick = onBack, modifier = Modifier.weight(1f)) { Text("返回") }
                Button(
                    onClick = { loadData(forceApps = true) },
                    enabled = !busy && !loading,
                    modifier = Modifier.weight(1f),
                ) { Text("刷新") }
            }

            Card {
                Column(
                    modifier = Modifier.padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        text = "模式",
                        style = COUITheme.textStyles.bodyS,
                        color = COUITheme.colorScheme.labelSecondary,
                    )
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Button(
                            onClick = { mode = "off" },
                            enabled = !busy && mode != "off",
                            modifier = Modifier.weight(1f),
                        ) { Text(if (mode == "off") "跟随 ✓" else "跟随") }
                        Button(
                            onClick = { mode = "blacklist" },
                            enabled = !busy && mode != "blacklist",
                            modifier = Modifier.weight(1f),
                        ) { Text(if (mode == "blacklist") "黑名单 ✓" else "黑名单") }
                        Button(
                            onClick = { mode = "whitelist" },
                            enabled = !busy && mode != "whitelist",
                            modifier = Modifier.weight(1f),
                        ) { Text(if (mode == "whitelist") "白名单 ✓" else "白名单") }
                    }
                    Text(
                        text = when {
                            selected.isEmpty() -> "未勾选应用：默认跟随订阅代理规则"
                            mode == "blacklist" -> "黑名单：已选 ${selected.size} 个应用直连，其余跟随订阅规则"
                            mode == "whitelist" -> "白名单：仅已选 ${selected.size} 个应用走代理，其余直连"
                            else -> "跟随订阅规则；已勾选 ${selected.size} 个应用，切换黑白名单后生效"
                        },
                        style = COUITheme.textStyles.caption,
                        color = COUITheme.colorScheme.labelSecondary,
                    )
                }
            }

            Card {
                Column(
                    modifier = Modifier.padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    TextField(
                        value = query,
                        onValueChange = { query = it },
                        label = "搜索应用名、包名或 UID",
                        singleLine = true,
                        enabled = !busy,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            text = "显示系统应用（含分身/多开实例）",
                            style = COUITheme.textStyles.bodyS,
                            modifier = Modifier.weight(1f),
                        )
                        Checkbox(
                            state = ToggleableState(showSystem),
                            onClick = {
                                if (!busy && !loading) {
                                    val next = !showSystem
                                    showSystem = next
                                    reloadAppsForSystem(next)
                                }
                            },
                        )
                    }
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Button(
                            onClick = {
                                filtered.forEach { selected[it.key] = it.uid }
                            },
                            enabled = !busy && !loading,
                            modifier = Modifier.weight(1f),
                        ) { Text("全选") }
                        Button(
                            onClick = { selected.clear() },
                            enabled = !busy && !loading,
                            modifier = Modifier.weight(1f),
                        ) { Text("清空") }
                        Button(
                            onClick = { save() },
                            enabled = !busy && !loading,
                            modifier = Modifier.weight(1f),
                        ) { Text("保存并应用") }
                    }
                    if (message.isNotBlank()) {
                        Text(
                            text = message,
                            style = COUITheme.textStyles.bodyS,
                            color = COUITheme.colorScheme.labelSecondary,
                        )
                    }
                    if (!loading) {
                        Text(
                            text = "已读取 ${apps.size} 个应用实例，勾选 ${selected.size} 个",
                            style = COUITheme.textStyles.caption,
                            color = COUITheme.colorScheme.labelSecondary,
                        )
                    }
                }
            }

            if (loading) {
                Text(
                    text = "读取应用列表中…",
                    style = COUITheme.textStyles.bodyS,
                    color = COUITheme.colorScheme.labelSecondary,
                )
            } else {
                LazyColumn(
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxWidth(),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    items(filtered, key = { it.key }) { app ->
                        val checked = selected.containsKey(app.key)
                        var label by remember(app.key) {
                            mutableStateOf(AppListCache.labels[app.packageName] ?: app.packageName)
                        }
                        LaunchedEffect(app.key) {
                            val cached = AppListCache.labels[app.packageName]
                            if (cached != null) {
                                label = cached
                                return@LaunchedEffect
                            }
                            val loaded = withContext(Dispatchers.IO) {
                                try {
                                    val pm = context.packageManager
                                    val info = pm.getApplicationInfo(app.packageName, 0)
                                    pm.getApplicationLabel(info).toString()
                                } catch (_: Exception) {
                                    app.packageName
                                }
                            }
                            AppListCache.labels[app.packageName] = loaded
                            label = loaded
                        }
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable(enabled = !busy) {
                                    if (checked) selected.remove(app.key)
                                    else selected[app.key] = app.uid
                                }
                                .padding(vertical = 4.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Checkbox(
                                state = ToggleableState(checked),
                                onClick = {
                                    if (checked) selected.remove(app.key)
                                    else selected[app.key] = app.uid
                                },
                            )
                            Column(
                                modifier = Modifier
                                    .weight(1f)
                                    .padding(start = 10.dp),
                            ) {
                                Text(
                                    text = if ((app.uid.toLongOrNull() ?: 0L) >= 100000L) "$label（分身）" else label,
                                    style = COUITheme.textStyles.bodyS,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                Text(
                                    text = "${app.packageName} · UID ${app.uid}",
                                    style = COUITheme.textStyles.caption,
                                    color = COUITheme.colorScheme.labelSecondary,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

data class ProxyStatus(
    val disabled: Boolean = true,
    val service: Boolean = false,
    val core: Boolean = false,
    val rules: Boolean = false,
    val source: String = "none",
    val mode: String = "rule",
    val subscriptionUrl: String = "",
    val subscriptionTime: Long = 0L,
    val logCleanupInterval: Long = 0L,
    val logLastCleanup: Long = 0L,
    val logNextCleanup: Long = 0L,
)

internal object RootShell {
    fun exec(command: String, timeoutSeconds: Long = 30): Pair<Int, String> {
        return try {
            val process = ProcessBuilder("/system/bin/su", "-c", command)
                .redirectErrorStream(true)
                .start()
            val out = StringBuilder()
            val reader = Thread {
                try {
                    process.inputStream.bufferedReader().useLines { lines ->
                        lines.forEach { out.appendLine(it) }
                    }
                } catch (_: Exception) {
                }
            }
            reader.start()
            val done = process.waitFor(timeoutSeconds, TimeUnit.SECONDS)
            if (!done) {
                process.destroy()
                try {
                    if (!process.waitFor(800, TimeUnit.MILLISECONDS)) {
                        process.destroyForcibly()
                    }
                } catch (_: Exception) {
                    process.destroyForcibly()
                }
                try {
                    process.inputStream.close()
                } catch (_: Exception) {
                }
                return 124 to (out.toString() + "\n命令超时").trim()
            }
            reader.join(1000)
            process.exitValue() to out.toString().trim()
        } catch (e: Exception) {
            val msg = e.message ?: e.toString()
            if (msg.contains("/system/bin/su") && (msg.contains("No such file") || msg.contains("error=2"))) {
                1 to "未在 KernelSU 中授予本应用 root 权限，请在 KernelSU 管理器 → 超级用户 中允许「透明代理」"
            } else {
                1 to msg
            }
        }
    }
}

private fun shellQuote(value: String): String = "'" + value.replace("'", "'\\''") + "'"

internal fun parseStatus(raw: String): ProxyStatus {
    val line = raw.lineSequence().map { it.trim() }
        .lastOrNull { it.startsWith("{") && it.endsWith("}") }
        ?: throw IllegalStateException(raw.ifBlank { "空响应" })
    val j = JSONObject(line)
    return ProxyStatus(
        disabled = j.optInt("disabled", 1) != 0,
        service = j.optInt("service", 0) != 0,
        core = j.optInt("core", 0) != 0,
        rules = j.optInt("rules", 0) != 0,
        source = j.optString("source", "none"),
        mode = j.optString("mode", "rule"),
        subscriptionUrl = j.optString("subscription_url", ""),
        subscriptionTime = j.optLong("subscription_time", 0L),
        logCleanupInterval = j.optLong("log_cleanup_interval", 0L),
        logLastCleanup = j.optLong("log_last_cleanup", 0L),
        logNextCleanup = j.optLong("log_next_cleanup", 0L),
    )
}

private fun sourceText(source: String): String = when (source) {
    "subscription" -> "订阅配置"
    "flclash" -> "FlClash 配置"
    else -> "无可用配置"
}

private fun modeText(mode: String): String = when (mode) {
    "global" -> "全局模式"
    "direct" -> "直连模式"
    else -> "规则模式"
}

private fun statusSummary(s: ProxyStatus): String = when {
    s.disabled -> "已停用，流量直连"
    s.service && s.core && s.rules -> "运行中，应用流量经代理核心转发"
    s.service -> "服务启动中，等待核心与规则就绪"
    else -> "已启用，等待服务启动"
}

private fun formatEpoch(epoch: Long): String {
    if (epoch <= 0) return "从未更新"
    return SimpleDateFormat("yyyy-MM-dd HH:mm", Locale.getDefault()).format(Date(epoch * 1000))
}

private fun durationLabel(seconds: Long): String {
    if (seconds <= 0L) return "已关闭"
    return when {
        seconds % 86400L == 0L -> "每 ${seconds / 86400L} 天"
        seconds % 3600L == 0L -> "每 ${seconds / 3600L} 小时"
        seconds % 60L == 0L -> "每 ${seconds / 60L} 分钟"
        else -> "每 ${seconds} 秒"
    }
}

private fun logIntervalButtonLabel(seconds: Long): String = when (seconds) {
    0L -> "定时：关闭"
    21600L -> "定时：6 小时"
    43200L -> "定时：12 小时"
    86400L -> "定时：24 小时"
    604800L -> "定时：7 天"
    else -> "定时：${durationLabel(seconds).removePrefix("每 ")}"
}

private fun nextLogCleanupInterval(current: Long): Long = when (current) {
    0L -> 21600L
    21600L -> 43200L
    43200L -> 86400L
    86400L -> 604800L
    else -> 0L
}

private fun logCleanupSummary(status: ProxyStatus): String {
    if (status.logCleanupInterval <= 0L) return "日志定时清理：已关闭"
    val next = if (status.logNextCleanup > 0L) "下次 ${formatEpoch(status.logNextCleanup)}" else "等待首次执行"
    val last = if (status.logLastCleanup > 0L) " · 上次 ${formatEpoch(status.logLastCleanup)}" else ""
    return "日志定时清理：${durationLabel(status.logCleanupInterval)} · $next$last"
}

@Composable
private fun StatusReadOnlyRow(title: String, summary: String) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 11.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(
            modifier = Modifier.weight(1f),
            verticalArrangement = Arrangement.spacedBy(2.dp),
        ) {
            Text(
                text = title,
                style = COUITheme.textStyles.bodyS,
                color = COUITheme.colorScheme.labelPrimary,
            )
            Text(
                text = summary,
                style = COUITheme.textStyles.caption,
                color = COUITheme.colorScheme.labelSecondary,
            )
        }
    }
}

private val NODE_GROUP_PREFERRED = listOf("🚀节点选择", "节点选择", "Proxy", "代理", "🚀 节点选择")
private val NODE_INFO_REGEX = Regex("^(剩余流量|套餐到期|过期|官网|重置|流量)")
private val NODE_GROUP_TYPES = setOf("Selector", "URLTest", "Fallback", "LoadBalance", "Relay")
private val NODE_SKIP_TYPES = setOf("Direct", "Reject", "RejectDrop", "Pass", "Compatible")

private data class NodeEntry(
    val name: String,
    val type: String,
    val isGroup: Boolean,
    val initialDelay: Int?,
)

private data class NodeState(
    val group: String,
    val now: String,
    val finalName: String,
    val entries: List<NodeEntry>,
)

private fun encodeNodePart(value: String): String =
    URLEncoder.encode(value, "UTF-8").replace("+", "%20")

private fun nodeDelayText(delay: Int?): String = when {
    delay == null -> "—"
    delay <= 0 -> "超时"
    else -> "$delay ms"
}

private fun latestNodeDelay(proxy: JSONObject): Int? {
    val history = proxy.optJSONArray("history") ?: return null
    if (history.length() == 0) return null
    val last = history.optJSONObject(history.length() - 1) ?: return null
    return last.optInt("delay", 0).coerceAtLeast(0)
}

private fun pickNodeGroup(proxies: JSONObject): String? {
    for (name in NODE_GROUP_PREFERRED) {
        val proxy = proxies.optJSONObject(name) ?: continue
        if (proxy.optString("type") == "Selector") return name
    }
    val keys = proxies.keys()
    while (keys.hasNext()) {
        val name = keys.next()
        if (name == "GLOBAL") continue
        val proxy = proxies.optJSONObject(name) ?: continue
        val all = proxy.optJSONArray("all")
        if (proxy.optString("type") == "Selector" && (all?.length() ?: 0) > 1) return name
    }
    return null
}

private fun resolveNode(proxies: JSONObject, start: String): String {
    var cur = start
    val seen = HashSet<String>()
    while (cur.isNotEmpty() && seen.add(cur)) {
        val proxy = proxies.optJSONObject(cur) ?: break
        if (proxy.optString("type") !in NODE_GROUP_TYPES) break
        val next = proxy.optString("now", "")
        if (next.isEmpty() || next == cur) break
        cur = next
    }
    return cur
}

private fun loadNodeState(): NodeState? {
    val (code, out) = RootShell.exec("/system/bin/curl -sS --max-time 8 $CTRL_API/proxies", 12)
    if (code != 0) return null
    val root = runCatching { JSONObject(out) }.getOrNull() ?: return null
    val proxies = root.optJSONObject("proxies") ?: return null
    val group = pickNodeGroup(proxies) ?: return null
    val groupProxy = proxies.optJSONObject(group) ?: return null
    val now = groupProxy.optString("now", "")
    val entries = ArrayList<NodeEntry>()
    val all = groupProxy.optJSONArray("all")
    if (all != null) {
        for (i in 0 until all.length()) {
            val name = all.optString(i)
            if (name.isEmpty() || NODE_INFO_REGEX.containsMatchIn(name)) continue
            val proxy = proxies.optJSONObject(name) ?: continue
            val type = proxy.optString("type", "")
            if (type in NODE_SKIP_TYPES) continue
            entries.add(NodeEntry(name, type, type in NODE_GROUP_TYPES, latestNodeDelay(proxy)))
        }
    }
    return NodeState(group, now, resolveNode(proxies, now), entries)
}

// 逐节点请求 /proxies/<name>/delay：单节点超时只受本次 timeout 控制，
// 不受订阅中 url-test 分组的 timeout 放大，也无需等待整组全部超时才有结果。
// 返回 >0 为延迟，0 为超时/失败，-1 为控制器不可达。
private fun probeNodeDelay(name: String): Int {
    val url = "$CTRL_API/proxies/${encodeNodePart(name)}/delay?timeout=$NODE_TEST_TIMEOUT_MS&url=${encodeNodePart(NODE_TEST_URL)}"
    val cmd = "/system/bin/curl -sS --max-time 5 -w '\\n%{http_code}' ${shellQuote(url)}"
    val (code, out) = RootShell.exec(cmd, 8)
    if (code != 0) return -1
    val nl = out.lastIndexOf('\n')
    val status = (if (nl >= 0) out.substring(nl + 1) else out).trim()
    if (status != "200") return 0
    val body = if (nl >= 0) out.substring(0, nl).trim() else ""
    val delay = runCatching { JSONObject(body).optInt("delay", 0) }.getOrDefault(0)
    return delay.coerceAtLeast(0)
}

private fun setNodeSelected(group: String, name: String): Boolean {
    val url = "$CTRL_API/proxies/${encodeNodePart(group)}"
    val body = JSONObject().put("name", name).toString()
    val cmd = "/system/bin/curl -sS --max-time 8 -o /dev/null -w '%{http_code}' -X PUT -H 'Content-Type: application/json' -d " +
        shellQuote(body) + " " + shellQuote(url)
    val (code, out) = RootShell.exec(cmd, 12)
    return code == 0 && out.trim() == "204"
}

private fun saveNodeSelection(group: String, name: String): Boolean {
    val cmd = "/system/bin/sh $CTRL set-node-selection " +
        shellQuote(encodeNodePart(group)) + " " + shellQuote(name)
    val (code, _) = RootShell.exec(cmd, 10)
    return code == 0
}

@Composable
private fun NodeScreen(onBack: () -> Unit) {
    val scope = rememberCoroutineScope()
    var state by remember { mutableStateOf<NodeState?>(null) }
    var delays by remember { mutableStateOf<Map<String, Int>>(emptyMap()) }
    var loading by remember { mutableStateOf(true) }
    var busy by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf("") }

    fun refresh() {
        if (busy) return
        loading = true
        message = ""
        scope.launch {
            val next = withContext(Dispatchers.IO) { loadNodeState() }
            if (next != null) {
                state = next
                delays = emptyMap()
            } else {
                message = "读取节点失败，请确认代理核心已运行"
            }
            loading = false
        }
    }

    fun selectNode(name: String) {
        val current = state ?: return
        if (busy || current.now == name) return
        busy = true
        message = "切换中…"
        scope.launch {
            val ok = withContext(Dispatchers.IO) { setNodeSelected(current.group, name) }
            if (ok) {
                val saved = withContext(Dispatchers.IO) { saveNodeSelection(current.group, name) }
                val fresh = withContext(Dispatchers.IO) { loadNodeState() }
                state = fresh ?: current.copy(now = name, finalName = name)
                message = if (saved) "已选择：$name" else "已切换，但保存节点选择失败"
            } else {
                message = "切换失败，请检查代理核心"
            }
            busy = false
        }
    }

    fun testAll() {
        val current = state ?: return
        if (busy) return
        val entries = current.entries
        val total = entries.size
        if (total == 0) return
        busy = true
        message = "测速中… 0 / $total"
        scope.launch {
            val updated = ConcurrentHashMap<String, Int>(delays)
            val gate = Semaphore(NODE_TEST_CONCURRENCY)
            var done = 0
            var good = 0
            var netFailed = 0
            coroutineScope {
                for (entry in entries) {
                    launch(Dispatchers.IO) {
                        val delay = gate.withPermit { probeNodeDelay(entry.name) }
                        updated[entry.name] = delay
                        withContext(Dispatchers.Main) {
                            done++
                            if (delay < 0) netFailed++ else if (delay > 0) good++
                            delays = updated.toMap()
                            message = "测速中… $done / $total"
                        }
                    }
                }
            }
            message = if (netFailed == total) "测速失败：无法连接代理控制器"
            else "测速完成：$good / $total 个节点可用"
            busy = false
        }
    }

    LaunchedEffect(Unit) { refresh() }
    BackHandler(onBack = onBack)

    Scaffold(
        topBar = {
            TopAppBar(
                title = "订阅节点",
                subtitle = "延迟测速 · 勾选切换",
            )
        },
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .padding(horizontal = 16.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Button(onClick = onBack, modifier = Modifier.weight(1f)) { Text("返回") }
                Button(
                    onClick = { refresh() },
                    enabled = !busy && !loading,
                    modifier = Modifier.weight(1f),
                ) { Text("刷新") }
            }

            Card {
                Column(
                    modifier = Modifier.padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    val current = state
                    val summary = if (current == null) {
                        "节点信息读取中…"
                    } else {
                        buildString {
                            append("当前分组：").append(current.group)
                            append("\n选中：").append(current.now)
                            if (current.finalName.isNotEmpty() && current.finalName != current.now) {
                                append(" → ").append(current.finalName)
                            }
                            val finalEntry = current.entries.firstOrNull { it.name == current.finalName }
                            val finalDelay = delays[current.finalName] ?: finalEntry?.initialDelay
                            if (finalDelay != null) append(" · ").append(nodeDelayText(finalDelay))
                        }
                    }
                    Text(
                        text = summary,
                        style = COUITheme.textStyles.bodyS,
                        color = COUITheme.colorScheme.labelSecondary,
                    )
                    Button(
                        onClick = { testAll() },
                        enabled = !busy && !loading && state != null,
                        modifier = Modifier.fillMaxWidth(),
                    ) { Text(if (busy) "处理中…" else "测速全部节点") }
                    if (message.isNotBlank()) {
                        Text(
                            text = message,
                            style = COUITheme.textStyles.caption,
                            color = COUITheme.colorScheme.labelSecondary,
                        )
                    }
                }
            }

            val currentState = state
            if (loading) {
                Text(
                    text = "读取节点列表中…",
                    style = COUITheme.textStyles.bodyS,
                    color = COUITheme.colorScheme.labelSecondary,
                )
            } else if (currentState == null || currentState.entries.isEmpty()) {
                Text(
                    text = "没有可选节点",
                    style = COUITheme.textStyles.bodyS,
                    color = COUITheme.colorScheme.labelSecondary,
                )
            } else {
                LazyColumn(
                    modifier = Modifier
                        .weight(1f)
                        .fillMaxWidth(),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                ) {
                    items(currentState.entries, key = { it.name }) { entry ->
                        val checked = currentState.now == entry.name
                        val delay = delays[entry.name] ?: entry.initialDelay
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clickable(enabled = !busy && !checked) { selectNode(entry.name) }
                                .padding(vertical = 4.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Checkbox(
                                state = ToggleableState(checked),
                                onClick = { if (!checked) selectNode(entry.name) },
                            )
                            Column(
                                modifier = Modifier
                                    .weight(1f)
                                    .padding(start = 10.dp),
                            ) {
                                Text(
                                    text = entry.name,
                                    style = COUITheme.textStyles.bodyS,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis,
                                )
                                Text(
                                    text = if (entry.isGroup) "自动选择组 · ${entry.type}" else entry.type,
                                    style = COUITheme.textStyles.caption,
                                    color = COUITheme.colorScheme.labelSecondary,
                                )
                            }
                            Text(
                                text = nodeDelayText(delay),
                                style = COUITheme.textStyles.bodyS,
                                color = COUITheme.colorScheme.labelSecondary,
                            )
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun ProxyScreen() {
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    var status by remember { mutableStateOf(ProxyStatus()) }
    var busy by remember { mutableStateOf(false) }
    var subUrl by rememberSaveable { mutableStateOf("") }
    var message by remember { mutableStateOf("") }
    var logMessage by remember { mutableStateOf("") }
    var logText by remember { mutableStateOf("") }
    var page by rememberSaveable { mutableStateOf(0) }
    val refreshMutex = remember { Mutex() }

    fun loadAll(showLog: Boolean = true) {
        scope.launch {
            refreshMutex.withLock {
                val (code, out) = withContext(Dispatchers.IO) {
                    RootShell.exec("/system/bin/sh $CTRL get-status", 25)
                }
                if (code == 0) {
                    try {
                        val parsed = parseStatus(out)
                        if (parsed != status) {
                            status = parsed
                            ProxyTileService.requestUpdate(context.applicationContext)
                        }
                        if (subUrl.isBlank() && parsed.subscriptionUrl.isNotBlank()) {
                            subUrl = parsed.subscriptionUrl
                        }
                    } catch (e: Exception) {
                        message = "状态解析失败：${e.message}"
                    }
                } else {
                    message = out.ifBlank { "读取状态失败（$code）" }
                }
                if (showLog) {
                    val (_, log) = withContext(Dispatchers.IO) {
                        RootShell.exec("tail -n 80 $LOG_PATH", 10)
                    }
                    if (log != logText) logText = log
                }
            }
        }
    }

    fun runAction(
        label: String,
        command: String,
        refreshDelayMs: Long = 2500L,
        toLog: Boolean = false,
    ) {
        if (busy) return
        busy = true
        if (toLog) logMessage = "$label 中…" else message = "$label 中…"
        scope.launch {
            val (code, out) = withContext(Dispatchers.IO) {
                RootShell.exec(command, 120)
            }
            val lastLine = out.lines().lastOrNull { it.isNotBlank() } ?: ""
            if (code == 0) {
                val text = lastLine.removePrefix("OK ").ifBlank { "$label 完成" }
                if (toLog) logMessage = text else message = text
                // Unlock the controls as soon as the command returns and refresh
                // immediately; the delayed pass waits for a newly started core.
                delay(300L)
            } else {
                val text = lastLine.ifBlank { "$label 失败（退出码 $code）" }
                if (toLog) logMessage = text else message = text
            }
            busy = false
            loadAll()
            if (code == 0 && refreshDelayMs > 300L) {
                scope.launch {
                    delay(refreshDelayMs - 300L)
                    loadAll(false)
                }
            }
        }
    }

    LifecycleResumeEffect(Unit) {
        loadAll()
        val poller = scope.launch {
            while (true) {
                delay(15_000)
                if (!busy && page == 0) loadAll(false)
            }
        }
        onPauseOrDispose { poller.cancel() }
    }

    AnimatedContent(
        targetState = page,
        transitionSpec = {
            val iosCurve = CubicBezierEasing(0.32f, 0.72f, 0.0f, 1.0f)
            if (targetState > initialState) {
                slideInHorizontally(tween(380, easing = iosCurve)) { it } togetherWith
                    slideOutHorizontally(tween(380, easing = iosCurve)) { -it / 3 }
            } else {
                slideInHorizontally(tween(380, easing = iosCurve)) { -it / 3 } togetherWith
                    slideOutHorizontally(tween(380, easing = iosCurve)) { it }
            }.using(SizeTransform(clip = false))
        },
        label = "page_transition",
    ) { currentPage ->
        when (currentPage) {
            1 -> AppFilterScreen(onBack = {
                page = 0
                loadAll(false)
            })
            2 -> NodeScreen(onBack = {
                page = 0
                loadAll(false)
            })
            else -> Scaffold(
        topBar = {
            TopAppBar(
                title = "透明代理",
                subtitle = "KernelSU · Concord Rust TPROXY",
            )
        },
    ) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            PreferenceCategory(title = "运行状态")
            Card {
                CardListGroup {
                    item {
                        SwitchPreference(
                            checked = !status.disabled,
                            onCheckedChange = { want ->
                                runAction(
                                    label = if (want) "启用" else "停用",
                                    command = "/system/bin/sh $CTRL " + (if (want) "enable" else "disable"),
                                    refreshDelayMs = 4000L,
                                )
                            },
                            title = "启用透明代理",
                            summary = statusSummary(status),
                            enabled = !busy,
                        )
                    }
                    item {
                        StatusReadOnlyRow("守护服务", if (status.service) "运行中" else "未运行")
                    }
                    item {
                        StatusReadOnlyRow("代理核心", if (status.core) "运行中" else "未运行")
                    }
                    item {
                        StatusReadOnlyRow("iptables 规则", if (status.rules) "已加载" else "未加载")
                    }
                    item {
                        StatusReadOnlyRow("配置来源", sourceText(status.source))
                    }
                    item {
                        StatusReadOnlyRow("订阅更新时间", formatEpoch(status.subscriptionTime))
                    }
                }
            }

            PreferenceCategory(title = "代理模式")
            Card {
                Column(
                    modifier = Modifier.padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Text(
                        text = "当前：" + modeText(status.mode),
                        style = COUITheme.textStyles.bodyS,
                        color = COUITheme.colorScheme.labelSecondary,
                    )
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Button(
                            onClick = {
                                runAction(
                                    label = "切换到规则模式",
                                    command = "/system/bin/sh $CTRL set-mode rule",
                                    refreshDelayMs = 4000L,
                                )
                            },
                            enabled = !busy && status.mode != "rule",
                            modifier = Modifier.weight(1f),
                        ) { Text(if (status.mode == "rule") "规则 ✓" else "规则") }
                        Button(
                            onClick = {
                                runAction(
                                    label = "切换到全局模式",
                                    command = "/system/bin/sh $CTRL set-mode global",
                                    refreshDelayMs = 4000L,
                                )
                            },
                            enabled = !busy && status.mode != "global",
                            modifier = Modifier.weight(1f),
                        ) { Text(if (status.mode == "global") "全局 ✓" else "全局") }
                        Button(
                            onClick = {
                                runAction(
                                    label = "切换到直连模式",
                                    command = "/system/bin/sh $CTRL set-mode direct",
                                    refreshDelayMs = 4000L,
                                )
                            },
                            enabled = !busy && status.mode != "direct",
                            modifier = Modifier.weight(1f),
                        ) { Text(if (status.mode == "direct") "直连 ✓" else "直连") }
                    }
                }
            }

            PreferenceCategory(title = "应用代理")
            Card {
                CardListGroup {
                    item {
                        ArrowPreference(
                            title = "应用代理控制",
                            summary = "跟随订阅 / 黑名单 / 白名单",
                            onClick = { page = 1 },
                        )
                    }
                }
            }

            PreferenceCategory(title = "代理节点")
            Card {
                CardListGroup {
                    item {
                        ArrowPreference(
                            title = "订阅节点",
                            summary = "查看延迟 / 勾选切换节点",
                            onClick = { page = 2 },
                        )
                    }
                }
            }

            PreferenceCategory(title = "订阅更新")
            Card {
                Column(
                    modifier = Modifier.padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    TextField(
                        value = subUrl,
                        onValueChange = { subUrl = it },
                        label = "Clash YAML 订阅 URL",
                        singleLine = true,
                        enabled = !busy,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Button(
                            onClick = {
                                val url = subUrl.trim()
                                if (!url.startsWith("http://") && !url.startsWith("https://")) {
                                    message = "订阅地址必须以 http:// 或 https:// 开头"
                                } else {
                                    runAction(
                                        label = "更新订阅",
                                        command = "/system/bin/sh $CTRL update-subscription " + shellQuote(url),
                                        refreshDelayMs = 6000L,
                                    )
                                }
                            },
                            enabled = !busy,
                            modifier = Modifier.weight(1f),
                        ) { Text("更新订阅") }
                        Button(
                            onClick = {
                                runAction(
                                    label = "移除订阅",
                                    command = "/system/bin/sh $CTRL remove-subscription",
                                    refreshDelayMs = 5000L,
                                )
                            },
                            enabled = !busy,
                            modifier = Modifier.weight(1f),
                        ) { Text("移除订阅") }
                    }
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Button(
                            onClick = {
                                runAction(
                                    label = "重启核心",
                                    command = "/system/bin/sh $CTRL restart",
                                    refreshDelayMs = 5000L,
                                )
                            },
                            enabled = !busy && !status.disabled,
                            modifier = Modifier.weight(1f),
                        ) { Text("重启核心") }
                        Button(
                            onClick = { loadAll() },
                            enabled = !busy,
                            modifier = Modifier.weight(1f),
                        ) { Text("刷新状态") }
                    }
                    if (message.isNotBlank()) {
                        Text(
                            text = message,
                            style = COUITheme.textStyles.bodyS,
                            color = COUITheme.colorScheme.labelSecondary,
                        )
                    }
                }
            }

            PreferenceCategory(title = "运行日志")
            Card {
                Column(
                    modifier = Modifier.padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Text(
                        text = logCleanupSummary(status),
                        style = COUITheme.textStyles.bodyS,
                        color = COUITheme.colorScheme.labelSecondary,
                    )
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Button(
                            onClick = {
                                runAction(
                                    label = "清空日志",
                                    command = "/system/bin/sh $CTRL clear-log",
                                    refreshDelayMs = 500L,
                                    toLog = true,
                                )
                            },
                            enabled = !busy,
                            modifier = Modifier.weight(1f),
                        ) { Text("清空日志") }
                        Button(
                            onClick = {
                                val next = nextLogCleanupInterval(status.logCleanupInterval)
                                runAction(
                                    label = "设置日志定时清理",
                                    command = "/system/bin/sh $CTRL set-log-cleanup-interval $next",
                                    refreshDelayMs = 600L,
                                    toLog = true,
                                )
                            },
                            enabled = !busy,
                            modifier = Modifier.weight(1f),
                        ) { Text(logIntervalButtonLabel(status.logCleanupInterval)) }
                    }
                    if (logMessage.isNotBlank()) {
                        Text(
                            text = logMessage,
                            style = COUITheme.textStyles.bodyS,
                            color = COUITheme.colorScheme.labelSecondary,
                        )
                    }
                    Text(
                        text = "定时按钮切换：关闭 → 6 小时 → 12 小时 → 24 小时 → 7 天",
                        style = COUITheme.textStyles.caption,
                        color = COUITheme.colorScheme.labelSecondary,
                    )
                    val shown = remember(logText) {
                        logText.lines().takeLast(60).joinToString("\n").ifBlank { "(空)" }
                    }
                    Text(
                        text = shown,
                        style = COUITheme.textStyles.caption.copy(fontFamily = FontFamily.Monospace),
                        color = COUITheme.colorScheme.labelSecondary,
                        modifier = Modifier.fillMaxWidth(),
                    )
                }
            }
        }
    }
        }
    }
}
