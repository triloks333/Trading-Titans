# App logo

The normal logo is `assets/logo/logo.png` (launcher icon) and
`assets/surya_yantra_icon-1.svg` (inside the app). Neither was changed for Christmas.

`newyear2027/` is the current festive logo, on Android from the release after
1 January 2027. `christmas/` was the one before it, until 28 December 2026.
`logo.png` is the full badge. `icon_foreground.png` is the same art without the
square frame, because Android cuts launcher icons to the phone's own shape. iOS
keeps the normal icon.

An installed app only changes its icon when the user installs an update, so each
swap needs a release.

## Back to the normal logo

1. In `lib/widgets/crown_logo.dart`, set `kFestiveLogoAsset` to `''`.
2. In `pubspec.yaml`, under `flutter_launcher_icons`, delete `image_path_android` and the
   three `adaptive_icon_*` lines.
3. Delete `android/app/src/main/res/mipmap-anydpi-v26/`. While it exists, Android 8 and
   later keep using the festive icon.
4. Run `dart run flutter_launcher_icons`.

## A new logo

1. Add a folder here with `logo.png` (square, transparent corners) and
   `icon_foreground.png` (1024 x 1024, transparent, with everything that matters inside
   the middle 626 px circle).
2. Point the paths in `pubspec.yaml` at them, set `adaptive_icon_background` to match, and
   set `ios: true` if iOS should change too.
3. Run `dart run flutter_launcher_icons`, and update `lib/widgets/crown_logo.dart`.
