package com.fluxstudio.planflow

import com.fluxstudio.planflow.PlanFlowLaunchIntentClassifier.Decision
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PlanFlowLaunchIntentClassifierTest {
    @Test
    fun widgetLaunchActionWithPlanflowData_isTagged() {
        assertEquals(Decision.TAG_ROUTE, classify(action = WIDGET_LAUNCH, scheme = "planflow", host = "voice-launcher"))
    }

    @Test
    fun viewPlanflowCalendar_isTagged() {
        assertEquals(Decision.TAG_ROUTE, classify(action = VIEW, scheme = "planflow", host = "calendar"))
    }

    @Test
    fun authCallback_isPassThrough() {
        assertEquals(
            Decision.PASS_THROUGH,
            classify(action = VIEW, scheme = "planflow", host = "auth-callback", flags = HISTORY, isRestore = true),
        )
    }

    @Test
    fun sendIcs_isPassThrough() {
        assertEquals(Decision.PASS_THROUGH, classify(action = SEND, scheme = "content", host = "com.example.calendar"))
        assertEquals(Decision.PASS_THROUGH, classify(action = SEND_MULTIPLE))
    }

    @Test
    fun notificationIntent_isPassThrough() {
        assertEquals(
            Decision.PASS_THROUGH,
            classify(action = NOTIFICATION, fromNewIntent = true),
        )
        assertEquals(
            Decision.PASS_THROUGH,
            classify(action = VIEW, scheme = "content", host = "com.example.calendar", fromNewIntent = true),
        )
    }

    @Test
    fun launcherOnNewIntent_isLauncherEntry() {
        assertEquals(
            Decision.LAUNCHER_ENTRY,
            classify(action = MAIN, categories = setOf(LAUNCHER), fromNewIntent = true),
        )
        assertEquals(Decision.PASS_THROUGH, classify(action = MAIN, categories = setOf(LAUNCHER)))
    }

    @Test
    fun launcherWithHistoryFlag_isNotLauncherEntry() {
        assertEquals(
            Decision.PASS_THROUGH,
            classify(action = MAIN, categories = setOf(LAUNCHER), flags = HISTORY, fromNewIntent = true),
        )
    }

    @Test
    fun freshColdLauncherIsObservedWithoutChangingItsPassThroughDecision() {
        fun observed(flags: Int = 0, isRestore: Boolean = false, hasData: Boolean = false) =
            PlanFlowLaunchIntentClassifier.isFreshColdLauncherEntry(MAIN, setOf(LAUNCHER), hasData, flags, isRestore)

        assertTrue(observed())
        assertFalse(observed(flags = HISTORY))
        assertFalse(observed(isRestore = true))
        assertFalse(observed(hasData = true))
        assertFalse(PlanFlowLaunchIntentClassifier.isFreshColdLauncherEntry(MAIN, emptySet(), false, 0, false))
        assertFalse(PlanFlowLaunchIntentClassifier.isFreshColdLauncherEntry(VIEW, setOf(LAUNCHER), false, 0, false))
        assertEquals(Decision.PASS_THROUGH, classify(action = MAIN, categories = setOf(LAUNCHER)))
    }

    @Test
    fun restoreWithWidgetIntent_isSanitized() {
        assertEquals(
            Decision.SANITIZE_STALE,
            classify(action = WIDGET_LAUNCH, scheme = "planflow", host = "voice-launcher", isRestore = true),
        )
    }

    @Test
    fun historyFlagWithWidgetIntent_isSanitized() {
        assertEquals(
            Decision.SANITIZE_STALE,
            classify(action = WIDGET_LAUNCH, scheme = "planflow", host = "calendar", flags = HISTORY),
        )
    }

    @Test
    fun alreadyTagged_isNotRetagged() {
        assertEquals(
            Decision.PASS_THROUGH,
            classify(action = WIDGET_LAUNCH, scheme = "planflow", host = "calendar", alreadyTagged = true),
        )
    }

    @Test
    fun consumeOnlyClearsTheConfirmedRoute() {
        fun canConsume(current: String?, expected: String?) =
            PlanFlowLaunchIntentClassifier.canConsumeRoute(WIDGET_LAUNCH, "planflow", "calendar", current, expected)

        assertTrue(canConsume(current = "process-1", expected = "process-1"))
        assertFalse(canConsume(current = "process-2", expected = "process-1"))
        assertFalse(canConsume(current = "process-2", expected = null))
        assertTrue(canConsume(current = null, expected = null))
    }

    @Test
    fun consumeDoesNotClearLauncherOrExternalIntents() {
        assertFalse(PlanFlowLaunchIntentClassifier.canConsumeRoute(MAIN, null, null, null, null))
        assertFalse(PlanFlowLaunchIntentClassifier.canConsumeRoute(VIEW, "planflow", "auth-callback", null, null))
        assertFalse(PlanFlowLaunchIntentClassifier.canConsumeRoute(SEND, "content", "calendar", null, null))
        assertFalse(PlanFlowLaunchIntentClassifier.canConsumeRoute(NOTIFICATION, null, null, null, null))
    }

    private fun classify(
        action: String?,
        categories: Set<String> = emptySet(),
        scheme: String? = null,
        host: String? = null,
        flags: Int = 0,
        isRestore: Boolean = false,
        fromNewIntent: Boolean = false,
        alreadyTagged: Boolean = false,
    ): Decision = PlanFlowLaunchIntentClassifier.classify(
        action = action,
        categories = categories,
        scheme = scheme,
        host = host,
        flags = flags,
        isRestore = isRestore,
        fromNewIntent = fromNewIntent,
        alreadyTagged = alreadyTagged,
    )

    private companion object {
        const val WIDGET_LAUNCH = "es.antonborri.home_widget.action.LAUNCH"
        const val MAIN = "android.intent.action.MAIN"
        const val VIEW = "android.intent.action.VIEW"
        const val SEND = "android.intent.action.SEND"
        const val SEND_MULTIPLE = "android.intent.action.SEND_MULTIPLE"
        const val LAUNCHER = "android.intent.category.LAUNCHER"
        const val NOTIFICATION = "com.dexterous.flutterlocalnotifications.SELECT_NOTIFICATION"
        const val HISTORY = 0x00100000
    }
}
