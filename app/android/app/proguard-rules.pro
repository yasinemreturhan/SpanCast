# SystemAudioCapture reads flutter_webrtc's MediaProjection with reflection
# (methodCallHandler -> getUserMediaImpl -> mVideoCapturers -> capturer ->
# mediaProjection); keep those names intact in release builds.
-keep class com.cloudwebrtc.webrtc.** { *; }
