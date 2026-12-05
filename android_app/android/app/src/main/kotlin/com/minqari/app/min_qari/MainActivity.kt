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
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

class MainActivity : FlutterActivity() {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var pendingMic: MethodChannel.Result? = null
    private var pendingPick: MethodChannel.Result? = null
    private var shareChannel: MethodChannel? = null
    private var flutterShareReady = false
    private val pendingShares = ArrayList<Map<String, Any?>>()
    private var recorder: AudioRecord? = null
    private var recordThread: Thread? = null
    @Volatile private var recording = false
    @Volatile private var micLevel = 0.0
    @Volatile private var mediaGeneration = 0
    private val recorded = ArrayList<Float>(16000 * 12)

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        IncomingShare.sweep(this)
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        dispatchShare(intent)
    }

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
                    "decode" -> decodeCall(call.argument<String>("path"), result)
                    "cacheShared" -> cacheSharedCall(call.argument<String>("uri"), result)
                    "discardTemp" -> {
                        val path = call.argument<String>("path")
                        if (!path.isNullOrBlank()) IncomingShare.deleteIfTemp(this, path)
                        result.success(null)
                    }
                    "cancelDecode" -> {
                        mediaGeneration += 1
                        result.success(null)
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
        shareChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.minqari.app/share")
        shareChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "ready" -> {
                    flutterShareReady = true
                    val queued = pendingShares.toList()
                    pendingShares.clear()
                    result.success(null)
                    mainHandler.post {
                        for (payload in queued) {
                            shareChannel?.invokeMethod("onShare", payload)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
        dispatchShare(intent)
    }

    private fun dispatchShare(source: Intent?) {
        val payload = IncomingShare.take(this, source) ?: return
        if (flutterShareReady && shareChannel != null) {
            mainHandler.post { shareChannel?.invokeMethod("onShare", payload) }
        } else {
            pendingShares.add(payload)
        }
    }

    private fun decodeCall(path: String?, result: MethodChannel.Result) {
        if (path.isNullOrBlank()) {
            result.error("decode", "مسار الملف فاضي.", null)
            return
        }
        val generation = ++mediaGeneration
        val replied = AtomicBoolean(false)
        Thread {
            try {
                val pcm = decodeToMono16k(path, generation)
                if (generation != mediaGeneration) throw DecodeCancelled()
                if (replied.compareAndSet(false, true)) {
                    postSuccess(result, mapOf("pcm" to floatsToBytes(pcm)))
                }
            } catch (_: DecodeCancelled) {
                if (replied.compareAndSet(false, true)) {
                    postError(result, "cancelled", "تم إلغاء المعالجة.")
                }
            } catch (error: MediaReadException) {
                if (replied.compareAndSet(false, true)) {
                    postError(result, error.code, error.message ?: "تعذّر قراءة الملف.")
                }
            } catch (_: Exception) {
                if (replied.compareAndSet(false, true)) {
                    postError(result, "corrupted", "تعذّر قراءة الملف. جرّب mp3 أو wav أو m4a أو mp4.")
                }
            }
        }.start()
    }

    private fun cacheSharedCall(uri: String?, result: MethodChannel.Result) {
        if (uri.isNullOrBlank()) {
            result.error("inaccessible", "تعذّر الوصول إلى الملف. أعد المشاركة من التطبيق الأصلي.", null)
            return
        }
        val generation = ++mediaGeneration
        val replied = AtomicBoolean(false)
        Thread {
            try {
                val cached = IncomingShare.copyToCache(this, uri) { mediaGeneration == generation }
                if (generation != mediaGeneration) throw DecodeCancelled()
                if (replied.compareAndSet(false, true)) postSuccess(result, cached)
            } catch (_: DecodeCancelled) {
                if (replied.compareAndSet(false, true)) {
                    postError(result, "cancelled", "تم إلغاء المعالجة.")
                }
            } catch (error: MediaReadException) {
                if (replied.compareAndSet(false, true)) {
                    postError(result, error.code, error.message ?: "تعذّر الوصول إلى الملف. أعد المشاركة من التطبيق الأصلي.")
                }
            } catch (_: Exception) {
                if (replied.compareAndSet(false, true)) {
                    postError(result, "inaccessible", "تعذّر الوصول إلى الملف. أعد المشاركة من التطبيق الأصلي.")
                }
            }
        }.start()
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
        if (result == null) return
        val uri = data?.data
        if (uri == null || resultCode != RESULT_OK) {
            result.success(null)
            return
        }
        result.success(
            mapOf(
                "uri" to uri.toString(),
                "name" to IncomingShare.displayName(this, uri),
            ),
        )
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

    private class UnsupportedCodec : Exception()

    private class PcmAudio(
        val bytes: ByteArray,
        val sampleRate: Int,
        val channels: Int,
        val encoding: Int,
    )

    private data class LocatedAudio(val index: Int, val format: MediaFormat, val mime: String)

    private fun decodeToMono16k(path: String, generation: Int): FloatArray {
        val extractor = MediaExtractor()
        try {
            openSource(extractor, path)
            val located = findAudioTrack(extractor)
            extractor.selectTrack(located.index)
            ensureActive(generation)
            val pcm = if (isRawAudio(located.mime)) {
                readRawPcm(extractor, located.format, generation)
            } else {
                try {
                    decodeWithCodec(extractor, located.format, located.mime, generation)
                } catch (error: DecodeCancelled) {
                    throw error
                } catch (error: MediaReadException) {
                    throw error
                } catch (_: UnsupportedCodec) {
                    if (located.mime.contains("wav", ignoreCase = true)) {
                        readRawPcm(extractor, located.format, generation)
                    } else {
                        throw MediaReadException(
                            "unsupported",
                            "صيغة الملف غير مدعومة. شارك ملف صوت أو فيديو مثل mp3 أو m4a أو mp4.",
                        )
                    }
                }
            }
            if (pcm.bytes.isEmpty()) throw MediaReadException("empty", "الملف فارغ.")
            val rate = if (pcm.sampleRate <= 0) 16000 else pcm.sampleRate
            val mono = toMonoFloat(pcm.bytes, max(pcm.channels, 1), pcm.encoding)
            if (mono.isEmpty()) throw MediaReadException("empty", "الملف فارغ.")
            return resample(mono, rate, 16000)
        } catch (error: DecodeCancelled) {
            throw error
        } catch (error: MediaReadException) {
            throw error
        } catch (_: Exception) {
            throw MediaReadException("corrupted", "تعذّر قراءة الملف. جرّب mp3 أو wav أو m4a أو mp4.")
        } finally {
            extractor.release()
        }
    }

    private fun openSource(extractor: MediaExtractor, path: String) {
        try {
            if (path.startsWith("content://") || path.startsWith("file://")) {
                extractor.setDataSource(this, Uri.parse(path), null)
            } else {
                extractor.setDataSource(path)
            }
        } catch (_: Exception) {
            throw MediaReadException("corrupted", "تعذّر قراءة الملف. جرّب mp3 أو wav أو m4a أو mp4.")
        }
    }

    private fun findAudioTrack(extractor: MediaExtractor): LocatedAudio {
        for (index in 0 until extractor.trackCount) {
            val candidate = extractor.getTrackFormat(index)
            val mime = candidate.getString(MediaFormat.KEY_MIME) ?: continue
            if (mime.startsWith("audio/")) return LocatedAudio(index, candidate, mime)
        }
        throw MediaReadException("no_audio", "الملف لا يحتوي على صوت.")
    }

    private fun isRawAudio(mime: String): Boolean {
        val value = mime.lowercase()
        return value == "audio/raw" || value == "audio/wave"
    }

    private fun ensureActive(generation: Int) {
        if (generation != mediaGeneration) throw DecodeCancelled()
    }

    private fun decodeWithCodec(
        extractor: MediaExtractor,
        format: MediaFormat,
        mime: String,
        generation: Int,
    ): PcmAudio {
        val codec = try {
            MediaCodec.createDecoderByType(mime)
        } catch (_: Exception) {
            throw UnsupportedCodec()
        }
        try {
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
                ensureActive(generation)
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
            return PcmAudio(pcm.toByteArray(), sampleRate, channels, encoding)
        } finally {
            try {
                codec.stop()
            } catch (_: Exception) {
            }
            try {
                codec.release()
            } catch (_: Exception) {
            }
        }
    }

    private fun readRawPcm(extractor: MediaExtractor, format: MediaFormat, generation: Int): PcmAudio {
        var sampleRate = if (format.containsKey(MediaFormat.KEY_SAMPLE_RATE)) format.getInteger(MediaFormat.KEY_SAMPLE_RATE) else 16000
        var channels = if (format.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) format.getInteger(MediaFormat.KEY_CHANNEL_COUNT) else 1
        val encoding = if (format.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
            format.getInteger(MediaFormat.KEY_PCM_ENCODING)
        } else {
            AudioFormat.ENCODING_PCM_16BIT
        }
        if (sampleRate <= 0) sampleRate = 16000
        if (channels <= 0) channels = 1
        val bytesPerSample = when (encoding) {
            AudioFormat.ENCODING_PCM_FLOAT -> 4
            AudioFormat.ENCODING_PCM_8BIT -> 1
            else -> 2
        }
        val maxBytes = 4 * 60 * sampleRate * channels * bytesPerSample
        val pcm = ByteArrayOutputStream()
        val buffer = ByteBuffer.allocate(256 * 1024)
        while (true) {
            ensureActive(generation)
            buffer.clear()
            val size = extractor.readSampleData(buffer, 0)
            if (size < 0) break
            val chunk = ByteArray(size)
            buffer.position(0)
            buffer.get(chunk, 0, size)
            pcm.write(chunk)
            if (pcm.size() >= maxBytes) break
            if (!extractor.advance()) break
        }
        return PcmAudio(pcm.toByteArray(), sampleRate, channels, encoding)
    }

    private fun toMonoFloat(bytes: ByteArray, channels: Int, encoding: Int): FloatArray {
        val channelCount = max(channels, 1)
        if (encoding == AudioFormat.ENCODING_PCM_8BIT) {
            val frameCount = bytes.size / channelCount
            val out = FloatArray(frameCount)
            var offset = 0
            for (frame in 0 until frameCount) {
                var sum = 0f
                for (channel in 0 until channelCount) {
                    val value = bytes[offset].toInt() and 0xFF
                    offset += 1
                    sum += (value - 128) / 128f
                }
                out[frame] = sum / channelCount
            }
            return out
        }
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
