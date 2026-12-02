package com.fluxstudio.planflow

internal object PlanFlowLaunchIntentClassifier {
    const val WIDGET_LAUNCH_ACTION = "es.antonborri.home_widget.action.LAUNCH"
    const val LAUNCH_TOKEN_PARAMETER = "pf_launch"

    private const val MAIN_ACTION = "android.intent.action.MAIN"
    private const val VIEW_ACTION = "android.intent.action.VIEW"
    private const val LAUNCHER_CATEGORY = "android.intent.category.LAUNCHER"
    private const val LAUNCHED_FROM_HISTORY_FLAG = 0x00100000

    enum class Decision {
        TAG_ROUTE,
        LAUNCHER_ENTRY,
        SANITIZE_STALE,
        PASS_THROUGH,
    }

    fun classify(
        action: String?,
        categories: Set<String>,
        scheme: String?,
        host: String?,
        flags: Int,
        isRestore: Boolean,
        fromNewIntent: Boolean,
        alreadyTagged: Boolean,
    ): Decision {
        val launchedFromHistory = (flags and LAUNCHED_FROM_HISTORY_FLAG) != 0
        if (action == MAIN_ACTION && scheme == null && LAUNCHER_CATEGORY in categories) {
            return if (fromNewIntent && !isRestore && !launchedFromHistory) {
                Decision.LAUNCHER_ENTRY
            } else {
                Decision.PASS_THROUGH
            }
        }
        if (!isRouteIntent(action, scheme, host)) return Decision.PASS_THROUGH
        if (isRestore || launchedFromHistory) return Decision.SANITIZE_STALE
        return if (alreadyTagged) Decision.PASS_THROUGH else Decision.TAG_ROUTE
    }

    fun canConsumeRoute(
        action: String?,
        scheme: String?,
        host: String?,
        currentToken: String?,
        expectedToken: String?,
    ): Boolean = isRouteIntent(action, scheme, host) && currentToken == expectedToken

    fun isFreshColdLauncherEntry(
        action: String?,
        categories: Set<String>,
        hasData: Boolean,
        flags: Int,
        isRestore: Boolean,
    ): Boolean = action == MAIN_ACTION && LAUNCHER_CATEGORY in categories &&
        !hasData && !isRestore && (flags and LAUNCHED_FROM_HISTORY_FLAG) == 0

    private fun isRouteIntent(action: String?, scheme: String?, host: String?): Boolean =
        (action == VIEW_ACTION || action == WIDGET_LAUNCH_ACTION) &&
            scheme.equals("planflow", ignoreCase = true) &&
            !host.equals("auth-callback", ignoreCase = true)
}
