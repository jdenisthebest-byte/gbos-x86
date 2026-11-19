#!/system/bin/sh
# Shared source-only boot/UI policy. Ship beside optimize.sh and oobe_apply.sh at
# /postinstall/fidebook/boot_policy.sh. Sourcing this file performs no actions.

fidebook_current_ui_user() (
    # Do not guess user 0/10 or fall back to a property when services are starting.
    # In headless mode user 0 may be current briefly, but is never the UI target.
    _fbp_headless=$(cmd user is-headless-system-user-mode 2>/dev/null) || return 1
    case "$_fbp_headless" in true|false) ;; *) return 1 ;; esac
    _fbp_user=$(am get-current-user 2>/dev/null) || return 1
    case "$_fbp_user" in ''|*[!0-9]*) return 1 ;; esac
    case "$_fbp_user" in 0|[1-9]*) ;; *) return 1 ;; esac
    [ "$_fbp_headless:$_fbp_user" != true:0 ] || return 1
    printf '%s\n' "$_fbp_user"
)

fidebook_default_global_setting() (
    # Only seed an absent value. A legacy port value cannot be distinguished from
    # a user's choice, so even an existing 0 must not be "repaired" at boot.
    [ "$#" = 2 ] || return 1
    _fbp_value=$(settings get global "$1" 2>/dev/null) || return 1
    [ "$_fbp_value" = null ] || return 0
    settings put global "$1" "$2" >/dev/null 2>&1
)

fidebook_desktop_defaults() (
    fidebook_default_global_setting enable_freeform_support 1 || return 1
    fidebook_default_global_setting force_resizable_activities 1 || return 1
    fidebook_default_global_setting enable_non_resizable_multi_window 1
)

fidebook_sync_liquid_glass_rros() (
    # With no argument, replay an explicit persistent preference at boot. An
    # absent preference leaves OverlayManager's per-user state alone. Static
    # branding overlays need no reset/enable pass and are deliberately untouched.
    _fbp_user=$(fidebook_current_ui_user) || return 1
    if [ "$#" -gt 0 ]; then
        _fbp_glass=$1
    else
        _fbp_glass=$(getprop persist.fidebook.liquid_glass 2>/dev/null) || return 1
    fi
    case "$_fbp_glass" in
        1|on|true) _fbp_action=enable ;;
        0|off|false) _fbp_action=disable ;;
        '') [ "$#" = 0 ] && return 0; return 1 ;;
        *) return 1 ;;
    esac
    # Software rendering changes only the effective RRO state, not the saved
    # choice, so moving back to a hardware GPU does not lose the user's toggle.
    _fbp_software=$(getprop ro.fidebook.software_rendering 2>/dev/null) || return 1
    if [ "$_fbp_software" = 1 ]; then
        _fbp_action=disable
    fi
    _fbp_list=$(cmd overlay list --user "$_fbp_user" 2>/dev/null) || return 1
    _fbp_plan=
    for _fbp_overlay in org.fidebookos.glass.framework org.fidebookos.glass.launcher org.fidebookos.glass.systemui; do
        _fbp_state=$(printf '%s\n' "$_fbp_list" | awk -v package="$_fbp_overlay" '
            $1 == "[x]" && $2 == package { print "enable" }
            $1 == "[" && $2 == "]" && $3 == package { print "disable" }
        ')
        # Missing targets, an unready overlay service, or unknown states must not
        # turn into a blanket disable/enable. Validate every target before writes.
        case "$_fbp_state" in enable|disable) ;; *) return 1 ;; esac
        [ "$_fbp_state" = "$_fbp_action" ] || _fbp_plan="$_fbp_plan $_fbp_overlay"
    done
    _fbp_result=0
    for _fbp_overlay in $_fbp_plan; do
        cmd overlay "$_fbp_action" --user "$_fbp_user" "$_fbp_overlay" >/dev/null 2>&1 || _fbp_result=1
    done
    return "$_fbp_result"
)
