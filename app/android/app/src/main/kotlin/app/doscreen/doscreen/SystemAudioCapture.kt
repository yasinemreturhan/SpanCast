package app.doscreen.doscreen

import android.annotation.SuppressLint
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.projection.MediaProjection
import android.os.Build
import android.util.Log
import com.cloudwebrtc.webrtc.FlutterWebRTCPlugin
import com.cloudwebrtc.webrtc.audio.AudioProcessingAdapter
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Sends the phone's own sound (videos, music, games) to the receiver.
 *
 * flutter_webrtc only captures the microphone on Android. This class records
 * the device playback with AudioPlaybackCapture (Android 10+, uses the same
 * MediaProjection as the screen capture) and writes it into the outgoing
 * WebRTC audio through the capture post-processing hook, which runs on every
 * 10 ms microphone frame. Without [mixMic] the microphone part is replaced, so
 * only the phone's sound is sent.
 */
object SystemAudioCapture {
    private const val TAG = "SystemAudioCapture"
    private const val RATE = 48000
    private const val RING_SIZE = RATE // 1 s of mono audio
    private const val TARGET_LATENCY = RATE / 25 // keep ~40 ms buffered

    @Volatile var mixMic: Boolean = false
    @Volatile var gain: Float = 1.0f

    private var record: AudioRecord? = null
    private var thread: Thread? = null
    @Volatile private var running = false

    private val ring = FloatArray(RING_SIZE)
    private var writePos = 0L
    private var readPos = 0.0
    private val lock = Object()
    @Volatile private var processingRate = RATE

    private val processor = object : AudioProcessingAdapter.ExternalAudioFrameProcessing {
        override fun initialize(sampleRateHz: Int, numChannels: Int) {
            processingRate = sampleRateHz
        }

        override fun reset(newRate: Int) {
            processingRate = newRate
        }

        override fun process(numBands: Int, numFrames: Int, buffer: ByteBuffer) {
            if (!running) return
            val samples = buffer.order(ByteOrder.nativeOrder()).asFloatBuffer()
            val count = minOf(numFrames, samples.limit())
            val step = RATE.toDouble() / processingRate.coerceAtLeast(8000)
            val keepMic = mixMic
            val g = gain * 32767f // WebRTC works on floats in int16 range
            synchronized(lock) {
                // Drop old audio if we fell behind, so the delay stays small.
                val available = writePos - readPos
                if (available > TARGET_LATENCY * 3) readPos = (writePos - TARGET_LATENCY).toDouble()
                for (i in 0 until count) {
                    var s = 0f
                    if (readPos + 1 < writePos) {
                        val idx = readPos.toLong()
                        s = ring[(idx % RING_SIZE).toInt()]
                        readPos += step
                    }
                    val mic = if (keepMic) samples.get(i) else 0f
                    samples.put(i, (mic + s * g).coerceIn(-32767f, 32767f))
                    val a = Math.abs(s * g)
                    if (a > injectedPeak) injectedPeak = a
                }
            }
            processedFrames += count
        }
    }

    // Diagnostics (used by the dev self-test build).
    @Volatile var processedFrames = 0L
    @Volatile var injectedPeak = 0f

    /** Plays a 440 Hz media tone for [ms] (dev self-test only). */
    fun playTestTone(ms: Int) {
        Thread {
            val rate = 48000
            val n = rate * ms / 1000
            val pcm = ShortArray(n) { i -> (Math.sin(2 * Math.PI * 440 * i / rate) * 12000).toInt().toShort() }
            val track = android.media.AudioTrack.Builder()
                .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
                .setAudioFormat(AudioFormat.Builder().setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(rate).setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build())
                .setBufferSizeInBytes(n * 2)
                .setTransferMode(android.media.AudioTrack.MODE_STATIC)
                .build()
            track.write(pcm, 0, n)
            track.play()
            Thread.sleep(ms.toLong() + 200)
            track.release()
        }.start()
    }

    /** True when the device can capture app playback (Android 10+). */
    val isSupported: Boolean get() = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q

    @SuppressLint("MissingPermission")
    fun start(withMic: Boolean): Boolean {
        if (!isSupported) return false
        stop()
        mixMic = withMic
        val projection = findScreenProjection() ?: run {
            Log.w(TAG, "no MediaProjection found (screen capture not running?)")
            return false
        }
        return try {
            val config = AudioPlaybackCaptureConfiguration.Builder(projection)
                .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
                .addMatchingUsage(AudioAttributes.USAGE_GAME)
                .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN)
                .build()
            val format = AudioFormat.Builder()
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(RATE)
                .setChannelMask(AudioFormat.CHANNEL_IN_STEREO)
                .build()
            val minBuf = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_STEREO, AudioFormat.ENCODING_PCM_16BIT)
            val rec = AudioRecord.Builder()
                .setAudioFormat(format)
                .setBufferSizeInBytes(maxOf(minBuf, RATE * 4 / 10))
                .setAudioPlaybackCaptureConfig(config)
                .build()
            if (rec.state != AudioRecord.STATE_INITIALIZED) {
                rec.release()
                return false
            }
            record = rec
            synchronized(lock) {
                writePos = 0
                readPos = 0.0
            }
            running = true
            rec.startRecording()
            thread = Thread({ readLoop(rec) }, "SpanCastSystemAudio").apply { start() }
            FlutterWebRTCPlugin.sharedSingleton?.audioProcessingController
                ?.capturePostProcessing?.addProcessor(processor)
            Log.i(TAG, "system audio capture started (mic mixed: $withMic)")
            true
        } catch (e: Exception) {
            Log.e(TAG, "start failed: ${e.message}")
            stop()
            false
        }
    }

    fun stop() {
        running = false
        try {
            FlutterWebRTCPlugin.sharedSingleton?.audioProcessingController
                ?.capturePostProcessing?.removeProcessor(processor)
        } catch (_: Exception) {
        }
        try {
            record?.stop()
        } catch (_: Exception) {
        }
        record?.release()
        record = null
        thread?.join(500)
        thread = null
    }

    private fun readLoop(rec: AudioRecord) {
        val buf = ShortArray(960 * 2) // 20 ms stereo
        while (running) {
            val n = rec.read(buf, 0, buf.size)
            if (n <= 0) continue
            synchronized(lock) {
                var i = 0
                while (i + 1 < n) {
                    // stereo -> mono
                    ring[(writePos % RING_SIZE).toInt()] = (buf[i] + buf[i + 1]) / 65536f
                    writePos++
                    i += 2
                }
            }
        }
    }

    /**
     * The MediaProjection created by flutter_webrtc for getDisplayMedia. It is
     * private inside the plugin, so it is read with reflection (the plugin's
     * classes are kept unobfuscated in proguard-rules.pro).
     */
    private fun findScreenProjection(): MediaProjection? {
        return try {
            val plugin = FlutterWebRTCPlugin.sharedSingleton ?: return null
            val handler = field(plugin, "methodCallHandler") ?: return null
            val gum = field(handler, "getUserMediaImpl") ?: return null
            val capturers = field(gum, "mVideoCapturers") as? Map<*, *> ?: return null
            for (info in capturers.values) {
                val capturer = info?.javaClass?.getField("capturer")?.get(info) ?: continue
                val projection = field(capturer, "mediaProjection") as? MediaProjection
                if (projection != null) return projection
            }
            null
        } catch (e: Exception) {
            Log.e(TAG, "projection lookup failed: ${e.message}")
            null
        }
    }

    private fun field(target: Any, name: String): Any? {
        var cls: Class<*>? = target.javaClass
        while (cls != null) {
            try {
                val f = cls.getDeclaredField(name)
                f.isAccessible = true
                return f.get(target)
            } catch (_: NoSuchFieldException) {
                cls = cls.superclass
            }
        }
        return null
    }
}
