# flox example

A small Flutter app whose screens have known performance problems. It is the
target for flox's own tests and for the examples in the main README.

| Route | What it does | Where the cost should land |
| --- | --- | --- |
| `/smooth-list` | Cheap list items | Nowhere: this is the control |
| `/build-jank` | Runs `expensiveChecksum` in every item build | UI thread, build phase |
| `/raster-jank` | Stacks backdrop blurs on every card | Raster thread |
| `/animated-images` | Shows two GIFs above a list that rests | Raster thread, for frames in which nothing changed |
| `/retained-memory` | Keeps 10,000 more `RetainedRecord` objects on every tap, for good | The Dart heap |
| `/blocked-ui` | Holds the UI thread in `sleep` for 15 seconds or 3 minutes on a tap | Nowhere: the app draws and answers nothing meanwhile |

How bad each screen gets depends on the device. Tune `workPerItem` in
`lib/scenarios/build_jank.dart` and `blurLayersPerCard` in
`lib/scenarios/raster_jank.dart`.

Measure in profile mode on a physical device. Debug builds and simulators do
not give representative numbers.

```console
flutter run --profile
```

A screen can scroll by itself, for recordings that need no hand on the
device, and for iOS, where no command can swipe for you. The app then opens
on that screen and swipes it down and back up until it is closed:

```console
flutter run --profile --dart-define=AUTOPLAY=/build-jank
```
