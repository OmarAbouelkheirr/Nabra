package com.minqari.app.min_qari

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaRecorder
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

class MainActivity : FlutterActivity() {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var pendingMic: MethodChannel.Result? = null
    private var pendingPick: MethodChannel.Result? = null
    private var recorder: AudioRecord? = null
    private var recordThread: Thread? = null
    @Volatile private var recording = false
    @Volatile private var micLevel = 0.0
    private val recorded = ArrayList<Float>(16000 * 12)

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.minqari.app/audio")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pickAudio" -> {
                        if (pendingPick != null) {
                            result.error("pick", "اختيار الملف شغّال بالفعل.", null)
                            return@setMethodCallHandler
                        }
                        pendingPick = result
                        val intent = Intent(Intent.ACTION_GET_CONTENT).apply {
                            type = "audio/*"
                            addCategory(Intent.CATEGORY_OPENABLE)
                            putExtra(
                                Intent.EXTRA_MIME_TYPES,
                                arrayOf("audio/*", "application/ogg", "video/mp4"),
                            )
                        }
                        @Suppress("DEPRECATION")
                        startActivityForResult(intent, 77)
                    }
                    "decode" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrBlank()) {
                            result.error("decode", "مسار الملف فاضي.", null)
                            return@setMethodCallHandler
                        }
                        Thread {
                            try {
                                val pcm = decodeToMono16k(path)
                                postSuccess(result, mapOf("pcm" to floatsToBytes(pcm)))
                            } catch (error: Exception) {
                                postError(result, "decode", error.message ?: "تعذّر قراءة الملف.")
                            }
                        }.start()
                    }
                    "startMic" -> startMic(result)
                    "stopMic" -> stopMic(result, keep = true)
                    "cancelMic" -> stopMic(result, keep = false)
                    "micLevel" -> result.success(micLevel)
                    "openSettings" -> {
                        val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                        intent.data = Uri.fromParts("package", packageName, null)
                        startActivity(intent)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun startMic(result: MethodChannel.Result) {
        if (recording) {
            result.error("mic", "التسجيل شغّال بالفعل.", null)
            return
        }
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            pendingMic = result
            ActivityCompat.requestPermissions(this, arrayOf(Manifest.permission.RECORD_AUDIO), 41)
            return
        }
        beginRecording(result)
    }

    @Deprecated("Android picker result")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != 77) return
        val result = pendingPick
        pendingPick = null
        result?.success(data?.data?.toString())
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != 41) return
        val result = pendingMic
        pendingMic = null
        if (result == null) return
        if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
            beginRecording(result)
        } else {
            result.error("permission", "إذن الميكروفون مطلوب عشان التسجيل.", null)
        }
    }

    private fun beginRecording(result: MethodChannel.Result) {
        val minBuffer = AudioRecord.getMinBufferSize(
            16000,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
        )
        if (minBuffer <= 0) {
            result.error("mic", "الميكروفون غير متاح.", null)
            return
        }
        var audio = AudioRecord(
            MediaRecorder.AudioSource.VOICE_RECOGNITION,
            16000,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
            max(minBuffer, 3200) * 2,
        )
        if (audio.state != AudioRecord.STATE_INITIALIZED) {
            audio.release()
            audio = AudioRecord(
                MediaRecorder.AudioSource.MIC,
                16000,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                max(minBuffer, 3200) * 2,
            )
        }
        if (audio.state != AudioRecord.STATE_INITIALIZED) {
            audio.release()
            result.error("mic", "تعذّر تشغيل الميكروفون.", null)
            return
        }
        synchronized(recorded) { recorded.clear() }
        micLevel = 0.0
        recording = true
        recorder = audio
        audio.startRecording()
        recordThread = Thread {
            val buffer = ShortArray(640)
            while (recording) {
                val count = audio.read(buffer, 0, buffer.size)
                if (count <= 0) continue
                var energy = 0.0
                synchronized(recorded) {
                    for (i in 0 until count) {
                        val sample = buffer[i] / 32768f
                        recorded.add(sample)
                        energy += sample * sample
                    }
                    if (recorded.size > 16000 * 12) {
                        recording = false
                    }
                }
                micLevel = sqrt(energy / count)
            }
        }.also { it.start() }
        result.success(null)
    }

    private fun stopMic(result: MethodChannel.Result, keep: Boolean) {
        recording = false
        val audio = recorder
        recorder = null
        try {
            audio?.stop()
        } catch (_: Exception) {
        }
        recordThread?.join(800)
        recordThread = null
        audio?.release()
        val samples = if (keep) synchronized(recorded) { recorded.toFloatArray() } else FloatArray(0)
        synchronized(recorded) { recorded.clear() }
        micLevel = 0.0
        if (keep) {
            result.success(mapOf("pcm" to floatsToBytes(samples)))
        } else {
            result.success(null)
        }
    }

    private fun decodeToMono16k(path: String): FloatArray {
        val extractor = MediaExtractor()
        try {
            if (path.startsWith("content://")) {
                extractor.setDataSource(this, Uri.parse(path), null)
            } else {
                extractor.setDataSource(path)
            }
            var track = -1
            lateinit var format: MediaFormat
            for (i in 0 until extractor.trackCount) {
                val candidate = extractor.getTrackFormat(i)
                val mime = candidate.getString(MediaFormat.KEY_MIME) ?: continue
                if (mime.startsWith("audio/")) {
                    track = i
                    format = candidate
                    break
                }
            }
            if (track < 0) {
                throw IllegalArgumentException("الملف لا يحتوي على صوت. جرّب mp3 أو wav أو m4a.")
            }
            extractor.selectTrack(track)
            val mime = format.getString(MediaFormat.KEY_MIME)!!
            val codec = MediaCodec.createDecoderByType(mime)
            codec.configure(format, null, null, 0)
            codec.start()
            var sampleRate = if (format.containsKey(MediaFormat.KEY_SAMPLE_RATE)) format.getInteger(MediaFormat.KEY_SAMPLE_RATE) else 16000
            var channels = if (format.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) format.getInteger(MediaFormat.KEY_CHANNEL_COUNT) else 1
            var encoding = AudioFormat.ENCODING_PCM_16BIT
            val pcm = ByteArrayOutputStream()
            val info = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false
            val maxBytes = 4 * 60 * sampleRate * max(channels, 1) * 4
            while (!outputDone) {
                if (!inputDone) {
                    val inIndex = codec.dequeueInputBuffer(10_000)
                    if (inIndex >= 0) {
                        val buffer = codec.getInputBuffer(inIndex)!!
                        val size = extractor.readSampleData(buffer, 0)
                        if (size < 0) {
                            codec.queueInputBuffer(inIndex, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            codec.queueInputBuffer(inIndex, 0, size, extractor.sampleTime, 0)
                            extractor.advance()
                        }
                    }
                }
                when (val outIndex = codec.dequeueOutputBuffer(info, 10_000)) {
                    MediaCodec.INFO_TRY_AGAIN_LATER -> Unit
                    MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val output = codec.outputFormat
                        if (output.containsKey(MediaFormat.KEY_SAMPLE_RATE)) sampleRate = output.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        if (output.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) channels = output.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        if (output.containsKey(MediaFormat.KEY_PCM_ENCODING)) encoding = output.getInteger(MediaFormat.KEY_PCM_ENCODING)
                    }
                    else -> if (outIndex >= 0) {
                        val buffer = codec.getOutputBuffer(outIndex)
                        if (buffer != null && info.size > 0) {
                            val chunk = ByteArray(info.size)
                            buffer.position(info.offset)
                            buffer.limit(info.offset + info.size)
                            buffer.get(chunk)
                            pcm.write(chunk)
                        }
                        codec.releaseOutputBuffer(outIndex, false)
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0 || pcm.size() >= maxBytes) {
                            outputDone = true
                        }
                    }
                }
            }
            codec.stop()
            codec.release()
            val mono = toMonoFloat(pcm.toByteArray(), channels, encoding)
            if (mono.isEmpty()) {
                throw IllegalArgumentException("الملف الصوتي فاضي.")
            }
            return resample(mono, sampleRate, 16000)
        } catch (error: IllegalArgumentException) {
            throw error
        } catch (error: Exception) {
            throw IllegalArgumentException("تعذّر قراءة الملف. جرّب mp3 أو wav أو m4a.")
        } finally {
            extractor.release()
        }
    }

    private fun toMonoFloat(bytes: ByteArray, channels: Int, encoding: Int): FloatArray {
        val channelCount = max(channels, 1)
        if (encoding == AudioFormat.ENCODING_PCM_FLOAT) {
            val count = bytes.size / 4
            val frameCount = count / channelCount
            val out = FloatArray(frameCount)
            val buffer = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
            for (frame in 0 until frameCount) {
                var sum = 0f
                for (channel in 0 until channelCount) {
                    sum += buffer.float
                }
                out[frame] = sum / channelCount
            }
            return out
        }
        val count = bytes.size / 2
        val frameCount = count / channelCount
        val out = FloatArray(frameCount)
        val buffer = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        for (frame in 0 until frameCount) {
            var sum = 0f
            for (channel in 0 until channelCount) {
                sum += buffer.short / 32768f
            }
            out[frame] = sum / channelCount
        }
        return out
    }

    private fun resample(input: FloatArray, fromRate: Int, toRate: Int): FloatArray {
        if (fromRate == toRate || input.isEmpty()) return input
        val outLength = (input.size.toLong() * toRate / fromRate).toInt()
        if (outLength <= 0) return FloatArray(0)
        val out = FloatArray(outLength)
        val window = max(1, fromRate / toRate)
        val step = fromRate.toDouble() / toRate
        for (i in 0 until outLength) {
            val center = (i * step).toInt()
            val start = max(0, center - window / 2)
            val end = min(input.size, start + window)
            var sum = 0.0
            for (j in start until end) {
                sum += input[j]
            }
            val count = end - start
            out[i] = if (count <= 0) 0f else (sum / count).toFloat()
        }
        return out
    }

    private fun floatsToBytes(samples: FloatArray): ByteArray {
        val buffer = ByteBuffer.allocate(samples.size * 4).order(ByteOrder.LITTLE_ENDIAN)
        for (sample in samples) {
            buffer.putFloat(sample)
        }
        return buffer.array()
    }

    private fun postSuccess(result: MethodChannel.Result, value: Any?) {
        mainHandler.post { result.success(value) }
    }

    private fun postError(result: MethodChannel.Result, code: String, message: String) {
        mainHandler.post { result.error(code, message, null) }
    }
}
