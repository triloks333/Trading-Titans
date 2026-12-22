package com.kwm.tradingtitans

import android.content.Context
import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.min

/** Cuts a piece out of any audio the phone can play and returns it as a WAV file. */
object SoundClip {
    const val MAX_MS = 10_000L
    private const val FADE_IN_MS = 10
    private const val FADE_OUT_MS = 250
    private const val TIMEOUT_MS = 30_000L

    fun cut(context: Context, uri: Uri, startMs: Long, lengthMs: Long): ByteArray {
        val startUs = startMs.coerceAtLeast(0) * 1000
        val lengthUs = lengthMs.coerceIn(1, MAX_MS) * 1000
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        try {
            extractor.setDataSource(context, uri, null)
            val track = (0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            } ?: throw IOException("no audio track")
            extractor.selectTrack(track)
            val format = extractor.getTrackFormat(track)
            extractor.seekTo(startUs, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            codec = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!)
            codec.configure(format, null, null, 0)
            codec.start()
            return decode(extractor, codec, format, startUs, lengthUs)
        } finally {
            codec?.release()
            extractor.release()
        }
    }

    private fun decode(extractor: MediaExtractor, codec: MediaCodec, input: MediaFormat, startUs: Long, lengthUs: Long): ByteArray {
        var format = input
        var out = FloatArray(0)
        var count = 0
        var wanted = Int.MAX_VALUE
        var inputDone = false
        val info = MediaCodec.BufferInfo()
        val giveUpAt = System.nanoTime() + TIMEOUT_MS * 1_000_000

        while (count < wanted) {
            if (System.nanoTime() > giveUpAt) throw IOException("took too long")
            if (!inputDone) {
                val i = codec.dequeueInputBuffer(10_000)
                if (i >= 0) {
                    val size = extractor.readSampleData(codec.getInputBuffer(i)!!, 0)
                    if (size < 0) {
                        codec.queueInputBuffer(i, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                        inputDone = true
                    } else {
                        codec.queueInputBuffer(i, 0, size, extractor.sampleTime, 0)
                        extractor.advance()
                    }
                }
            }
            val o = codec.dequeueOutputBuffer(info, 10_000)
            if (o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) format = codec.outputFormat
            if (o < 0) continue
            if (info.size > 0) {
                val rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                wanted = (lengthUs * rate / 1_000_000).toInt()
                if (out.size < wanted) out = out.copyOf(wanted)
                val data = codec.getOutputBuffer(o)!!
                data.position(info.offset).limit(info.offset + info.size)
                val mono = toMono(data, format.getInteger(MediaFormat.KEY_CHANNEL_COUNT), encodingOf(format))
                // The seek lands on or before the start, so the first buffers are early.
                val early = ((startUs - info.presentationTimeUs) * rate / 1_000_000).coerceIn(0, mono.size.toLong()).toInt()
                val from = if (count == 0) early else 0
                val n = min(mono.size - from, wanted - count)
                mono.copyInto(out, count, from, from + n)
                count += n
            }
            codec.releaseOutputBuffer(o, false)
            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break
        }
        if (count == 0) throw IOException("no sound in that part")
        return wav(out.copyOf(count), format.getInteger(MediaFormat.KEY_SAMPLE_RATE))
    }

    private fun encodingOf(format: MediaFormat): Int =
        if (format.containsKey(MediaFormat.KEY_PCM_ENCODING)) format.getInteger(MediaFormat.KEY_PCM_ENCODING)
        else AudioFormat.ENCODING_PCM_16BIT

    fun toMono(data: ByteBuffer, channels: Int, encoding: Int): FloatArray {
        data.order(ByteOrder.nativeOrder())
        val next: () -> Float
        val total: Int
        when (encoding) {
            AudioFormat.ENCODING_PCM_16BIT -> data.asShortBuffer().let { b -> total = b.remaining(); next = { b.get() / 32768f } }
            AudioFormat.ENCODING_PCM_FLOAT -> data.asFloatBuffer().let { b -> total = b.remaining(); next = { b.get() } }
            else -> throw IOException("unsupported sample format $encoding")
        }
        return FloatArray(total / channels) {
            var sum = 0f
            repeat(channels) { sum += next() }
            sum / channels
        }
    }

    /** 16-bit mono WAV, brought up to a normal level and faded so the cut does not click. */
    fun wav(samples: FloatArray, rate: Int): ByteArray {
        val peak = samples.maxOf { abs(it) }
        val gain = if (peak > 0f) min(4f, 0.89f / peak) else 1f
        val fadeIn = min(samples.size / 4, rate * FADE_IN_MS / 1000).coerceAtLeast(1)
        val fadeOut = min(samples.size / 4, rate * FADE_OUT_MS / 1000).coerceAtLeast(1)
        val bytes = samples.size * 2
        val b = ByteBuffer.allocate(44 + bytes).order(ByteOrder.LITTLE_ENDIAN)
        b.put("RIFF".toByteArray()).putInt(36 + bytes).put("WAVEfmt ".toByteArray())
        b.putInt(16).putShort(1).putShort(1).putInt(rate).putInt(rate * 2).putShort(2).putShort(16)
        b.put("data".toByteArray()).putInt(bytes)
        for (i in samples.indices) {
            val fade = min(1f, min(i.toFloat() / fadeIn, (samples.size - 1 - i).toFloat() / fadeOut))
            b.putShort((samples[i] * gain * fade * 32767f).toInt().coerceIn(-32768, 32767).toShort())
        }
        return b.array()
    }
}
