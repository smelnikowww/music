# JGit Android patch

JGit 6.10.0 uses `java.util.zip.InflaterInputStream` with `Inflater` instances
shared via `InflaterCache`. On Android, `InflaterInputStream.close()`
unconditionally calls `Inflater.end()`, even for an externally supplied
inflater. JGit then returns an ended inflater to its cache and later reuses it,
causing `NullPointerException: Inflater has been closed` while reading large
loose/packed objects (for example during checkout/pull).

Patched classes (sources in `src/`):

- `SafeInflaterInputStream` — closes only the underlying stream, leaving the
  shared inflater to JGit's `InflaterCache`.
- `UnpackedObject` — uses `SafeInflaterInputStream`.
- `LargePackedWholeObject` — uses `SafeInflaterInputStream`.
- `PackInserter` — uses `SafeInflaterInputStream`.

The resulting jar is `android/app/libs/org.eclipse.jgit-6.10.0-android.jar`
(based on the upstream 6.10.0.202406032230-r jar).
