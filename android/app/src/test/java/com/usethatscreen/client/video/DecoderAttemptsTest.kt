package com.usethatscreen.client.video

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class DecoderAttemptsTest {
    @Test fun triesHardwareConfigurationsBeforeSoftwareAndStops() {
        val attempts = DecoderAttempts("hardware", "software")
        assertEquals(DecoderAttempt("hardware", true, true), attempts.next())
        assertEquals(DecoderAttempt("hardware", false, true), attempts.next())
        assertEquals(DecoderAttempt("hardware", false, false), attempts.next())
        assertEquals(DecoderAttempt("software", false, false), attempts.next())
        assertNull(attempts.next())
        assertNull(attempts.next())
    }

    @Test fun doesNotRepeatPrimaryWhenSoftwareIsAlreadySelected() {
        val attempts = DecoderAttempts("software", "software")
        repeat(3) { attempts.next() }
        assertNull(attempts.next())
    }

    @Test fun retriesWorkingDecoderOnceBeforeAdvancing() {
        val attempts = DecoderAttempts("hardware", "software")
        val first = attempts.next()
        attempts.markOutput()
        assertEquals(first, attempts.next())
        assertEquals(DecoderAttempt("hardware", false, true), attempts.next())
    }

    @Test fun doesNotInventFallbackWhenNoneIsAvailable() {
        val attempts = DecoderAttempts(null, null)
        repeat(3) { assertEquals(null, attempts.next()?.name) }
        assertNull(attempts.next())
    }
}
