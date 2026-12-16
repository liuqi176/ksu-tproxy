package com.dsh.ksu.tproxy

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.widget.Toast

class TilePreferencesActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val webui = Intent(Intent.ACTION_VIEW).apply {
            setClassName(KSU_WEBUI_PACKAGE, KSU_WEBUI_ACTIVITY)
            putExtra("id", MODULE_ID)
            putExtra("name", MODULE_NAME)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        try {
            startActivity(webui)
        } catch (_: Exception) {
            val launch = packageManager.getLaunchIntentForPackage(KSU_WEBUI_PACKAGE)
            if (launch != null) {
                startActivity(launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            } else {
                Toast.makeText(this, "未安装 KSU WebUI", Toast.LENGTH_SHORT).show()
            }
        }
        finish()
    }

    companion object {
        private const val KSU_WEBUI_PACKAGE = "io.github.a13e300.ksuwebui"
        private const val KSU_WEBUI_ACTIVITY = "io.github.a13e300.ksuwebui.WebUIActivity"
        private const val MODULE_ID = "ksu-tproxy"
        private const val MODULE_NAME = "透明代理"
    }
}
