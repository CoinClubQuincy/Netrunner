package io.github.coinclubquincy.netrunner

import androidx.compose.foundation.layout.Column
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.text.font.FontWeight

/**
 * Attribution Information required by Exhibit B of the CPAL-1.0 license covering NetRunner's
 * original files (LICENSES/CPAL-1.0.txt). Section 14 requires a prominent display when the
 * application launches, so the lock screen shows it from the first frame and Settings repeats it.
 * Keep these identical to Exhibit B; Scripts/netrunner_license_map.py checks them.
 */
object Attribution {
    const val PHRASE = "NetRunner — Developed by R. Quincy Jones."
    const val COPYRIGHT = "Copyright (c) 2026 R. Quincy Jones"
    const val URL = "https://github.com/CoinClubQuincy/Netrunner"
    const val LICENSE = "CPAL-1.0"
}

@Composable
fun Credit(modifier: Modifier = Modifier) {
    Column(modifier) {
        Text(Attribution.PHRASE, style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.SemiBold,
            modifier = Modifier.semantics { heading() })
        Text("${Attribution.COPYRIGHT} · ${Attribution.URL} · ${Attribution.LICENSE}",
            style = MaterialTheme.typography.labelSmall, color = Tokens.muted)
    }
}
