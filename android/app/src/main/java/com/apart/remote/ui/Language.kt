package com.apart.remote.ui

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.apart.remote.AppLanguage
import com.apart.remote.R
import com.apart.remote.Store
import com.apart.remote.text

@Composable
fun LanguageScreen(store: Store) = Background {
    Column(
        Modifier.align(Alignment.Center).safeDrawingPadding().verticalScroll(rememberScrollState()).widthIn(max = 428.dp).padding(24.dp),
        Arrangement.spacedBy(28.dp), Alignment.CenterHorizontally,
    ) {
        LogoTile(56.dp)
        Column(horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text("A/Part", fontSize = 34.sp, fontWeight = FontWeight.Bold)
            Text(text(R.string.choose_language), style = Theme.headline, color = Theme.secondary)
        }
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            for (l in AppLanguage.entries) {
                val on = l == store.language
                Row(
                    Modifier.fillMaxWidth().glass(CircleShape, if (on) Theme.indigo.copy(alpha = 0.5f) else Theme.glass)
                        .clickable(role = Role.RadioButton) { store.language = l }.padding(horizontal = 20.dp, vertical = 15.dp),
                    Arrangement.SpaceBetween, Alignment.CenterVertically,
                ) {
                    Text(l.title, style = Theme.body, fontWeight = FontWeight.SemiBold)
                    if (on) Icon(Icons.Rounded.Check, null, tint = Theme.accent)
                }
            }
        }
        Pill(text(R.string.continue_button), Modifier.fillMaxWidth(), prominent = true) { store.languageChosen = true }
    }
}
