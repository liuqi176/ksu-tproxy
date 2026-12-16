package com.dsh.ksu.tproxy

import android.graphics.Color
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import io.github.suqi8.coui.kmp.basic.Button
import io.github.suqi8.coui.kmp.basic.Card
import io.github.suqi8.coui.kmp.basic.CardListGroup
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
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.TimeUnit

internal const val CTRL = "/data/adb/modules/ksu-tproxy/scripts/tproxy.sh"
private const val LOG_PATH = "/data/adb/ksu-tproxy/tproxy.log"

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
    else -> "未运行"
}

private fun formatEpoch(epoch: Long): String {
    if (epoch <= 0) return "从未更新"
    return SimpleDateFormat("yyyy-MM-dd HH:mm", Locale.getDefault()).format(Date(epoch * 1000))
}

@Composable
private fun ProxyScreen() {
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    var status by remember { mutableStateOf(ProxyStatus()) }
    var busy by remember { mutableStateOf(false) }
    var subUrl by rememberSaveable { mutableStateOf("") }
    var message by remember { mutableStateOf("") }
    var logText by remember { mutableStateOf("") }

    fun loadAll(showLog: Boolean = true) {
        scope.launch {
            val (code, out) = withContext(Dispatchers.IO) {
                RootShell.exec("/system/bin/sh $CTRL get-status", 25)
            }
            if (code == 0) {
                try {
                    val parsed = parseStatus(out)
                    status = parsed
                    ProxyTileService.requestUpdate(context.applicationContext)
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
                logText = log
            }
        }
    }

    fun runAction(label: String, command: String, refreshDelayMs: Long = 2500L) {
        if (busy) return
        busy = true
        message = "$label 中…"
        scope.launch {
            val (code, out) = withContext(Dispatchers.IO) {
                RootShell.exec(command, 120)
            }
            val lastLine = out.lines().lastOrNull { it.isNotBlank() } ?: ""
            if (code == 0) {
                message = lastLine.removePrefix("OK ").ifBlank { "$label 完成" }
                delay(refreshDelayMs)
            } else {
                message = lastLine.ifBlank { "$label 失败（退出码 $code）" }
            }
            busy = false
            loadAll()
        }
    }

    LaunchedEffect(Unit) { loadAll() }
    LaunchedEffect(Unit) {
        while (true) {
            delay(5000)
            if (!busy) loadAll(false)
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = "透明代理",
                subtitle = "KernelSU · mihomo TPROXY",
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
                        ArrowPreference(
                            title = "守护服务",
                            summary = if (status.service) "运行中" else "未运行",
                            onClick = { if (!busy) loadAll() },
                        )
                    }
                    item {
                        ArrowPreference(
                            title = "代理核心",
                            summary = if (status.core) "运行中" else "未运行",
                            onClick = { if (!busy) loadAll() },
                        )
                    }
                    item {
                        ArrowPreference(
                            title = "iptables 规则",
                            summary = if (status.rules) "已加载" else "未加载",
                            onClick = { if (!busy) loadAll() },
                        )
                    }
                    item {
                        ArrowPreference(
                            title = "配置来源",
                            summary = sourceText(status.source),
                            onClick = { if (!busy) loadAll() },
                        )
                    }
                    item {
                        ArrowPreference(
                            title = "订阅更新时间",
                            summary = formatEpoch(status.subscriptionTime),
                            onClick = { if (!busy) loadAll() },
                        )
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

            PreferenceCategory(title = "订阅更新")
            Card {
                Column(
                    modifier = Modifier.padding(12.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    TextField(
                        value = subUrl,
                        onValueChange = { subUrl = it },
                        label = "Clash / mihomo YAML 订阅 URL",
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
                Column(modifier = Modifier.padding(12.dp)) {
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
