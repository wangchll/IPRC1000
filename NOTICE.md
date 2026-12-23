# License scope and third-party notices

The original IPRC1000 Adapter source code and documentation are licensed under
the MIT License in `LICENSE`.

The MIT License does not replace or override the licenses and rights described
below.

## BlueZ SBC 2.2

This project uses the BlueZ SBC library 2.2, Copyright its contributors,
under the GNU Lesser General Public License version 2.1 or later
(`LGPL-2.1-or-later`). Files for the separate command-line tools included in
the upstream source archive are marked `GPL-2.0-or-later` by their authors.

The unmodified corresponding source archive is included at
`Vendor/Source/sbc-2.2.tar.xz` and inside the packaged application Resources.
The archive was downloaded from the official kernel.org Bluetooth directory.

Source: https://www.kernel.org/pub/linux/bluetooth/sbc-2.2.tar.xz
License: https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html

The library remains under its upstream license and is not relicensed under the
project's MIT License. The corresponding source and build script are provided
so recipients can rebuild the library and relink the application.

## VibeStick WeChat Input helper

`Vendor/VibeStick/wechat_input.swift` is adapted from the VibeStick project's
`bridge/tools/vibe_stick_wechat_input.swift`, Copyright (c) 2026 Gary Zhang,
under the MIT License. The bundled version adds an audio-only mode and a
readiness message so the adapter can own Fn and temporary microphone routing.
The upstream license is preserved in `Vendor/VibeStick/LICENSE` and in the
packaged helper's Resources directory.

Source: https://github.com/wangchll/VibeStick

## IPRC1000 product photograph

The IPRC1000 product photograph shown in the application is cropped from the
product documentation page supplied for this adapter project.

Source: https://qzxx.com/product/32864.html

Copyright and other rights in the source photograph remain with their
respective owner. `App/Assets/IPRC1000-Remote.png`, and portions of screenshots
that reproduce that photograph, are not licensed under the project's MIT
License.

## IPRC1000 Mic

The optional standalone HAL bundle is built from BlackHole v0.7.3,
Copyright © 2019–2026 Existential Audio Inc., GPL v3.
Upstream https://github.com/ExistentialAudio/BlackHole at fd80bb03a7e64de91f95698acff67168d28ab195.
Vendor/Source/BlackHole-0.7.3.tar.gz contains the upstream driver source,
resources and license. scripts/build-mic.sh sets the device names, UID,
bundle and factory identifiers and builds both architectures. Both files
are included in the application Resources in the full installer.
