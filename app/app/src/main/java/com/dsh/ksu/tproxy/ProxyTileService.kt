package com.dsh.ksu.tproxy

import android.content.ComponentName
import android.content.Context
import android.graphics.drawable.Icon
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.util.concurrent.atomic.AtomicBoolean

class ProxyTileService : TileService() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val busy = AtomicBoolean(false)
    private var refreshJob: Job? = null

    override fun onTileAdded() {
        super.onTileAdded()
        refresh()
    }

    override fun onStartListening() {
        super.onStartListening()
        startRefreshLoop()
    }

    override fun onStopListening() {
        refreshJob?.cancel()
        refreshJob = null
        super.onStopListening()
    }

    override fun onClick() {
        super.onClick()
        if (!busy.compareAndSet(false, true)) return
        scope.launch {
            try {
                val before = readStatus()
                if (before == null) {
                    paintUnknown()
                    return@launch
                }
                val enable = before.disabled
                val command = "/system/bin/sh $CTRL " + (if (enable) "enable" else "disable")
                val (code, _) = withContext(Dispatchers.IO) { RootShell.exec(command, 120) }
                if (code == 0) {
                    var after = readStatus()
                    for (i in 0 until 12) {
                        val done = if (enable) {
                            after != null && !after.disabled && after.service && after.core && after.rules
                        } else {
                            after != null && after.disabled
                        }
                        if (done) break
                        delay(500L)
                        after = readStatus()
                    }
                    if (after != null) paint(after) else paintUnknown()
                } else {
                    val after = readStatus()
                    if (after != null) paint(after) else paintUnknown()
                }
            } finally {
                busy.set(false)
            }
        }
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    private fun refresh() {
        scope.launch {
            if (!busy.get()) {
                val status = readStatus()
                if (status != null) paint(status) else paintUnknown()
            }
        }
    }

    private fun startRefreshLoop() {
        refreshJob?.cancel()
        refreshJob = scope.launch {
            while (isActive) {
                if (!busy.get()) {
                    val status = readStatus()
                    if (status != null) paint(status) else paintUnknown()
                }
                delay(2000L)
            }
        }
    }

    private suspend fun readStatus(): ProxyStatus? = withContext(Dispatchers.IO) {
        val (code, out) = RootShell.exec("/system/bin/sh $CTRL get-status", 25)
        if (code != 0) return@withContext null
        runCatching { parseStatus(out) }.getOrNull()
    }

    private fun paint(status: ProxyStatus) {
        val tile = qsTile ?: return
        val ready = !status.disabled && status.service && status.core && status.rules
        val subtitle = when {
            status.disabled -> "已停用"
            ready -> "运行中"
            else -> "未就绪"
        }
        tile.state = if (ready) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.label = "透明代理"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) tile.subtitle = subtitle
        tile.contentDescription = "透明代理：$subtitle"
        tile.icon = Icon.createWithResource(this, R.drawable.ic_tile_proxy)
        tile.updateTile()
    }

    private fun paintUnknown() {
        val tile = qsTile ?: return
        tile.state = Tile.STATE_INACTIVE
        tile.label = "透明代理"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) tile.subtitle = "无法读取"
        tile.contentDescription = "透明代理：无法读取状态"
        tile.icon = Icon.createWithResource(this, R.drawable.ic_tile_proxy)
        tile.updateTile()
    }

    companion object {
        fun requestUpdate(context: Context) {
            try {
                TileService.requestListeningState(
                    context,
                    ComponentName(context, ProxyTileService::class.java),
                )
            } catch (_: Exception) {
            }
        }
    }
}
