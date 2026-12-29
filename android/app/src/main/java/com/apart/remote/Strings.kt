package com.apart.remote

import android.content.Context
import android.content.res.Configuration
import android.content.res.Resources
import androidx.annotation.StringRes
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.util.Locale

enum class AppLanguage(val code: String, val title: String) {
    En("en", "English"), Es("es", "Español"), Pt("pt", "Português"), Ru("ru", "Русский");

    companion object {
        fun of(code: String?) = entries.find { it.code == code }

        fun system(): AppLanguage {
            val locales = Resources.getSystem().configuration.locales
            return (0 until locales.size()).firstNotNullOfOrNull { of(locales[it].language) } ?: En
        }
    }
}

object Strings {
    private var resources by mutableStateOf<Resources?>(null)

    fun use(context: Context, language: AppLanguage) {
        val config = Configuration(context.resources.configuration)
        config.setLocale(Locale.forLanguageTag(language.code))
        resources = context.applicationContext.createConfigurationContext(config).resources
    }

    fun get(@StringRes id: Int, args: Array<out String>): String {
        val r = resources ?: return ""
        return if (args.isEmpty()) r.getString(id) else r.getString(id, *args)
    }
}

fun text(@StringRes id: Int, vararg args: String): String = Strings.get(id, args)
