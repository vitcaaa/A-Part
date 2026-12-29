<p align="center"><img src="windows/design/icon.png" width="150" alt=""></p>
<h1 align="center">A∕Part</h1>
<p align="center">Your own Windows PC or Mac, in your phone.<br>
Direct connection, no accounts, no intermediate servers.</p>
<p align="center">
<a href="../../releases/latest/download/A-Part.exe"><img src="windows/design/button-windows.svg" alt="Windows" height="36"></a>
<a href="../../releases/latest/download/A-Part.dmg"><img src="windows/design/button-macos.svg" alt="macOS" height="36"></a>
<a href="../../releases/latest/download/A-Part.apk"><img src="windows/design/button-android.svg" alt="Android" height="36"></a>
<a href="../../releases/latest/download/A-Part.ipa"><img src="windows/design/button-ios.svg" alt="iOS" height="36"></a>
</p>
<p align="center"><b>English</b> · <a href="README.ru.md">Русский</a></p>

<p align="center"><img src="windows/design/ios.webp" width="760" alt="The iPhone app: computers, a session and settings"></p>

## Features

<table>
<tr><td width="50%"><b>🖥️ Screen, mouse, keyboard</b><br>Trackpad and touch modes, gestures, a key bar, hardware keyboards</td><td width="50%"><b>⚡ Hardware video</b><br>H.264, H.265 and AV1 on the graphics card. An idle screen uses almost no traffic</td></tr>
<tr><td width="50%"><b>🔒 Screen lock</b><br>The monitors show a blurred wallpaper, the mouse and keyboard are blocked, and you keep working from the phone</td><td width="50%"><b>🌙 Wake-on-LAN</b><br>Turn the computer on, restart it and turn it off from the phone</td></tr>
<tr><td width="50%"><b>📁 Files both ways</b><br>“Send to phone” in the context menu; photos and files from the phone to the desktop</td><td width="50%"><b>💻 Several computers</b><br>For each one you see whether it is online and whether its screen is locked</td></tr>
<tr><td width="50%"><b>👻 Virtual display</b><br>No monitor connected? A virtual one is enabled automatically</td><td width="50%"><b>🔐 Encryption</b><br>AES-256-GCM, and the connection code is never sent over the network</td></tr>
</table>

<p align="center"><img src="windows/design/lock-en.webp" width="760" alt="The locked screen of the computer"></p>

## Quick start

1. **Computer.** Run `A-Part.exe`, or open `A-Part.dmg` on a Mac and drag A∕Part to Applications. You will see the **connection code**.
2. **Phone.** Install the app, tap “+” and enter the address of the computer and the code.
3. That is all for the local network. To connect from anywhere, forward the port in the router: see the full guide below.

<p align="center"><img src="windows/design/menu-en.webp" width="760" alt="The connection code and the icon menu on Windows"></p>

> [!NOTE]
> The programs have no paid developer signatures. SmartScreen may show a warning on Windows; on a Mac allow the start in System Settings → Privacy & Security.
> The IPA is not signed: install it with Sideloadly or a similar tool.

> [!WARNING]
> Without a public IP address, Wake-on-LAN works only from Android: in the settings of the computer in the app, enter the broadcast address of the local network, for example `192.168.1.255`, in “WoL address”. It does not work on iPhone because of iOS restrictions. Everything else works in the local network on both.

## Details

<details>
<summary><b>Requirements</b></summary>

| | |
|---|---|
| Computer | Windows 10 2004 or later, 64-bit. The context menu command is in the main menu in Windows 11 |
| Mac | macOS 12.3 or later, Intel or Apple silicon |
| iPhone | iOS 26 or later |
| Android | Android 10 or later |
| Network | The local network, or a public IP address with port forwarding to connect from outside |

</details>

<details>
<summary><b>Full setup guide and differences on a Mac</b></summary>

1. **Computer.** Run `A-Part.exe` and confirm the Windows prompt. The program installs itself as a service, opens TCP port 31313
   in the Windows firewall, enables Wake-on-LAN, turns off Fast Startup and shows the **connection code**.
   The code is always available in the menu of the icon in the notification area. The program is not signed with a
   commercial certificate, so SmartScreen may show a warning.
   **On a Mac**, open `A-Part.dmg` and drag A/Part to Applications. Start it, then allow *Screen recording*
   and *Accessibility* in System Settings → Privacy & Security and restart A/Part. Everything opens from the slash icon in the menu bar.
2. **Router** (only to connect from outside). Forward two ports to the local IP address of the computer:

   | Protocol | Port | Purpose |
   |---|---|---|
   | TCP | 31313 | remote access |
   | UDP | 31313 | Wake-on-LAN |

   To wake a computer that is turned off, reserve its IP address (DHCP reservation) and bind it to the MAC address
   (ARP binding), if the router supports it.
3. **BIOS** (only for Wake-on-LAN). Enable waking by the network adapter (“Wake on LAN”, “Power On By PCI-E”) and turn off
   “ErP” and “Deep Sleep”.
4. **Phone.** Install the app, choose the language, tap “+” and enter its address, port and code.
   - Android: install `A-Part.apk`.
   - iPhone: the IPA is not signed; install it with Sideloadly or a similar tool and your Apple ID.

The same instructions are in the app: Settings → Setup guide.

If port 31313 does not suit you, choose “Change the port…” in the icon menu on the computer, then enter the new port on the phone
(⋯ → Edit) and in the router.

To update, run the new `A-Part.exe`: the code and the settings are kept. To remove, use “Remove A/Part…” in the icon menu.
“Quit A/Part” only stops the program: it starts again with the computer, or when you open it yourself.
Everything the program needs is inside the one `.exe` file.
The log is in `%ProgramData%\APart\log.txt`.

#### Differences on a Mac

- The program works after you log in to the Mac, not on the login screen.
- Wake-on-LAN wakes a Mac from sleep only, not after a shutdown.
- There is no AV1 encoding and no virtual display.
- “Send files to the phone…” is in the icon menu and in the Services menu of Finder.
- The keys of the phone are translated: Win is ⌘, Alt is ⌥, Ctrl is ⌃.
- After each rebuild macOS asks for the permissions again, because the program has no paid developer signature.

The log is in `~/Library/Application Support/APart/log.txt`.

</details>

<details>
<summary><b>Video codecs</b></summary>

| Codec | Encoding on the computer | Decoding on the phone |
|---|---|---|
| H.264 | any graphics card | any phone |
| H.265 | GeForce GTX 900, Radeon RX 400, Intel Core 6th generation or later | almost any phone |
| AV1 | GeForce RTX 40, Radeon RX 7000, Intel Arc or later | in hardware on iPhone 15 Pro and later and on recent Android phones; in software on others (the app shows a warning) |

If the computer or the phone does not support the chosen codec, H.264 is used.

</details>

<details>
<summary><b>Security</b></summary>

- All traffic is encrypted with **AES-256-GCM**. The keys are derived from the connection code for every connection.
- The code consists of 10 random characters (about 50 bits) and is never sent over the network. It is strengthened with PBKDF2 (600,000 iterations),
  which makes guessing it from recorded traffic impractically slow. Codes of 20 characters from earlier versions keep working.
- After 5 failed attempts an address is blocked for 15 minutes.
- Only one phone can be connected at a time, and the computer shows a notification when a device connects.
- There is no forward secrecy: someone who recorded the traffic and later obtained the code could decrypt it. If the code may have
  become known, change it in the icon menu.
- While a phone is connected, the screen lock does not cover the Ctrl+Alt+Del screen, UAC prompts and games in exclusive full screen.

The installer adds a one-time certificate, created during the build, to the trusted root certificates, publishers and people of the computer. Windows requires it
to show the context menu command and to install the virtual display driver, which runs in user mode, not in the kernel. The private key of the certificate is deleted
immediately after the build, and the certificate itself is removed together with the program.

</details>

<details>
<summary><b>Building from source</b></summary>

```
windows/   the program for the computer, C++ (Win32, Media Foundation, Direct3D 11)
macos/     the program for a Mac, Swift (AppKit, ScreenCaptureKit, VideoToolbox)
ios/       the iPhone app, Swift and SwiftUI
android/   the Android app, Kotlin and Jetpack Compose
```

**Windows.** `windows\build.bat`. Requires Visual Studio Build Tools with the C++ workload and a Windows SDK.
The virtual display driver in `windows/display` is compiled only if the Windows Driver Kit is installed; otherwise the build takes the ready `prebuilt/APartDisplay.dll`.

**macOS.** Double-click `macos/build.command` on a Mac, or run `bash macos/build.command`. Only Apple's Command Line Tools are required, not
the full Xcode; the script starts their installation if they are missing. It creates `macos/A∕Part.dmg` with one program for
both Intel and Apple silicon, and offers to install it right away.
To install it from the image, for example on another Mac, open the image and drag A/Part to Applications. The program is not notarized by Apple, so if macOS
blocks the first start, allow it in System Settings → Privacy & Security → Open Anyway.

**Android.** `android\build.bat`, or open `android` in Android Studio. Requires JDK 17 or later and the Android SDK, found through
`ANDROID_HOME` or in `android\sdk`. For your own release key, create `android\keystore.properties`:

```
storeFile=apart.keystore
storePassword=…
keyAlias=apart
```

Without this file the app is signed with the debug key.

**iOS.** On a Mac: double-click `ios/build_ipa.command`, or run `bash ios/build_ipa.command`. Requires Xcode 26 or later; the script downloads
XcodeGen, Meson and Ninja to `~/Library/Caches/apart-ios` if they are missing and creates `ios/A∕Part.ipa`.
Without a Mac: `ios\build_ipa.bat` builds the IPA with GitHub Actions in a private repository of your account.

**Texts.** The mobile apps: edit `android/locales/app.json` and run `python android/locales/make.py`. The Windows program: `windows/src/strings.inc`. The Mac program: `macos/src/Strings.swift`.

#### Protocol

TCP; every frame is `[u32 length][body]`, big-endian. The handshake is `APRT | version | nonce[32]` in both directions.
Version 2 is used for codes shorter than 16 characters: HKDF-SHA256(PBKDF2-SHA256(code, `apart-v2`, 600000), nonceC‖nonceS, `apart-v2 c2s` / `apart-v2 s2c`).
Version 1 is used for longer ones: HKDF-SHA256(code, nonceC‖nonceS, `apart-v1 c2s` / `apart-v1 s2c`). After that every body is AES-256-GCM
with the nonce `00000000‖u64 counter`. The message types are listed in [`windows/src/crypto.h`](windows/src/crypto.h).

</details>

<details>
<summary><b>Third-party components</b></summary>

See the notices of the [iPhone app](ios/THIRD_PARTY_NOTICES.md) and the [Android app](android/THIRD_PARTY_NOTICES.md). The programs for Windows and macOS use only system components.

</details>

## License

[ASA License](LICENSE) (Aerosol Source-Available License): free to use anywhere, including at work and in companies, to change and to share. Forks must publish their source code under the same license and have their own name.
Charging for A∕Part, for a fork or for a program with either of them built in, showing advertising in them and publishing them in the App Store or Google Play require permission from vitcaaa: vitcaaathirdtacc@gmail.com.
