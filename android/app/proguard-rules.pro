# Keep youtubedl-android, Apache Commons Compress (ZipExtraField reflection),
# and Jackson classes used during runtime initialization and JSON parsing.
-keep class com.yausername.** { *; }
-keep class org.apache.commons.compress.** { *; }
-dontwarn org.apache.commons.compress.**
-keep class com.fasterxml.jackson.** { *; }
-dontwarn com.fasterxml.jackson.**
