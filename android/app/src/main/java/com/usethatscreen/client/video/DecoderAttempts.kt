package com.usethatscreen.client.video

internal data class DecoderAttempt(val name: String?, val vendorKeys: Boolean, val tuning: Boolean)

internal class DecoderAttempts(primary: String?, software: String?) {
    private val attempts = buildList {
        add(DecoderAttempt(primary, true, true))
        add(DecoderAttempt(primary, false, true))
        add(DecoderAttempt(primary, false, false))
        if (software != null && software != primary) add(DecoderAttempt(software, false, false))
    }
    private var index = -1
    private var producedOutput = false

    fun markOutput() {
        producedOutput = true
    }

    fun next(): DecoderAttempt? {
        if (producedOutput) {
            producedOutput = false
        } else {
            index++
        }
        return attempts.getOrNull(index)
    }
}
