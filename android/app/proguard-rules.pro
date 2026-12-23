-keep class com.smelnikowww.music.** { *; }
-keep class io.flutter.** { *; }
-keep class com.ryanheise.audioservice.** { *; }
-keep class org.eclipse.jgit.** { *; }
-dontwarn org.eclipse.jgit.**

# Flutter Play Store split compatibility classes are optional at runtime.
-dontwarn com.google.android.play.core.**
-dontwarn org.slf4j.impl.StaticLoggerBinder
