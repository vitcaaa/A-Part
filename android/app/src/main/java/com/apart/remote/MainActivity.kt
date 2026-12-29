package com.apart.remote

import android.content.Context
import android.content.res.Configuration
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.SystemBarStyle
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.apart.remote.ui.App

class MainActivity : ComponentActivity() {
    private lateinit var store: Store
    private var session by mutableStateOf<Session?>(null)

    var picking = false

    private val main = Handler(Looper.getMainLooper())
    private val suspendSession = Runnable { if (!picking) session?.suspend() }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val dark = SystemBarStyle.dark(0)
        enableEdgeToEdge(dark, dark)
        val demo = if (BuildConfig.DEBUG) intent.getStringExtra("demo") else null
        store = Store(applicationContext, demo, intent.getStringExtra("lang").takeIf { demo != null })
        if (demo == "transfer" || demo == "session") open(store.computers.first())
        setContent { App(store, session, ::open, ::close) }
    }

    private fun open(computer: Computer) { session = Session(applicationContext, store, computer).also { it.connect() } }

    private fun close() {
        session?.disconnect()
        session = null
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        Strings.use(applicationContext, store.language)
    }

    override fun onStop() {
        super.onStop()
        main.postDelayed(suspendSession, 10_000)
    }

    override fun onStart() {
        super.onStart()
        main.removeCallbacks(suspendSession)
        picking = false
        session?.resume()
    }

    override fun onDestroy() {
        main.removeCallbacks(suspendSession)
        session?.disconnect()
        super.onDestroy()
    }
}
