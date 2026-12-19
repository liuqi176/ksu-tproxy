package com.dsh.ksu.tproxy

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Explicit broadcast sent by the module controller after enable/disable/restart.
 * It asks SystemUI to bind the tile service so the tile immediately re-reads
 * module status instead of waiting for the next manual refresh.
 */
class TileRefreshReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action != ACTION_REFRESH_TILE) return
        ProxyTileService.requestUpdate(context.applicationContext)
    }

    companion object {
        const val ACTION_REFRESH_TILE = "com.dsh.ksu.tproxy.ACTION_REFRESH_TILE"
    }
}
