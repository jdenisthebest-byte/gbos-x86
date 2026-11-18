#!/system/bin/sh
# oobe_apply.sh [--boot|--watch|--fx]:
#   - Applies settings chosen in the Material 3 FideBook Setup Wizard (org.fidebookos.setup)
#     and enforces strict first-boot-only execution.
#   - Applies live Liquid Glass & Motion Blur toggles from Android Settings
#     (org.fidebookos.settings.visual -> --fx) with zero reboot required.

OOBE_DIR="${FIDEBOOK_OOBE_DIR:-/data/local/tmp/fidebook_oobe}"
DONE_FILE="${FIDEBOOK_OOBE_DONE:-/data/local/tmp/.fidebook_oobe_done}"
MISC_DONE="${FIDEBOOK_MISC_DONE:-/data/misc/fidebook_oobe_done}"
FIRST_BOOT_STAMP="${FIDEBOOK_FIRST_BOOT_STAMP:-/data/misc/fidebook_first_boot_done}"
PERSIST_CFG="${FIDEBOOK_PERSIST_CFG:-/postinstall/fidebook/fidebook.cfg}"
SETUP_APK="${FIDEBOOK_SETUP_APK:-/postinstall/fidebook/branding/app/FideBookSetup.apk}"
SETUP_TMP_APK="${FIDEBOOK_SETUP_TMP_APK:-/data/local/tmp/FideBookSetup.apk}"

upsert_cfg_key() { # $1=KEY $2=VALUE
  [ -f "$PERSIST_CFG" ] && [ -w "$PERSIST_CFG" ] || return 0
  if grep -q "^#*$1=" "$PERSIST_CFG" 2>/dev/null; then
    sed -i "s|^#*$1=.*|$1=$2|" "$PERSIST_CFG" 2>/dev/null || true
  else
    echo "$1=$2" >> "$PERSIST_CFG" 2>/dev/null || true
  fi
}

apply_liquid_glass_rros() { # $1=1|0
  if [ "$1" = "0" ] || [ "$1" = "off" ] || [ "$1" = "false" ]; then
    setprop persist.fidebook.liquid_glass 0 2>/dev/null || true
    for _ov in org.fidebookos.glass.framework org.fidebookos.glass.launcher org.fidebookos.glass.systemui; do
      cmd overlay disable --user 0 "$_ov" >/dev/null 2>&1 || true
      cmd overlay disable --user 10 "$_ov" >/dev/null 2>&1 || true
    done
  else
    setprop persist.fidebook.liquid_glass 1 2>/dev/null || true
    for _ov in org.fidebookos.glass.framework org.fidebookos.glass.launcher org.fidebookos.glass.systemui; do
      cmd overlay enable --user 0 "$_ov" >/dev/null 2>&1 || true
      cmd overlay enable --user 10 "$_ov" >/dev/null 2>&1 || true
    done
  fi
}

apply_live_fx() {
  [ -f "$OOBE_DIR/fx.trigger" ] || return 0
  rm -f "$OOBE_DIR/fx.trigger" 2>/dev/null || true
  [ -f "$OOBE_DIR/fx.cmd" ] || return 0

  _lg=$(sed -n 's/^LIQUID_GLASS=\([01a-z]*\).*/\1/p' "$OOBE_DIR/fx.cmd" | head -n 1)
  _lv=$(sed -n 's/^LIQUID_GLASS_LEVEL=\([123]\).*/\1/p' "$OOBE_DIR/fx.cmd" | head -n 1)
  _mb=$(sed -n 's/^MOTION_BLUR=\([a-z0-9]*\).*/\1/p' "$OOBE_DIR/fx.cmd" | head -n 1)

  case "$_lv" in
    1|2|3)
      setprop persist.fidebook.liquid_glass_level "$_lv" 2>/dev/null || true
      upsert_cfg_key LIQUID_GLASS_LEVEL "$_lv"
      ;;
  esac
  case "$_lg" in
    0|off|false)
      apply_liquid_glass_rros 0
      upsert_cfg_key LIQUID_GLASS 0
      ;;
    1|on|true)
      apply_liquid_glass_rros 1
      upsert_cfg_key LIQUID_GLASS 1
      ;;
  esac
  case "$_mb" in
    ui|all|off|0)
      setprop persist.fidebook.motion_blur "$_mb" 2>/dev/null || true
      upsert_cfg_key MOTION_BLUR "$_mb"
      ;;
  esac
  sync 2>/dev/null || true
}

mark_never_again() {
  setprop persist.sys.fidebook.oobe_done 1 2>/dev/null || true
  mkdir -p "$(dirname "$MISC_DONE")" 2>/dev/null || true
  : > "$MISC_DONE" 2>/dev/null || true
  : > "$FIRST_BOOT_STAMP" 2>/dev/null || true
  : > "$DONE_FILE" 2>/dev/null || true
  chmod 0644 "$DONE_FILE" "$MISC_DONE" "$FIRST_BOOT_STAMP" 2>/dev/null || true
  upsert_cfg_key OOBE_SETUP 0
  sync 2>/dev/null || true
}

check_started() {
  if [ -f "$OOBE_DIR/started.flag" ]; then
    rm -f "$OOBE_DIR/started.flag"
    # Confirm SetupActivity stayed alive past initialization (or already completed) before locking stamp
    if [ "${FIDEBOOK_SKIP_PID_CHECK:-0}" = "1" ] || [ -f "$OOBE_DIR/done.flag" ] || pidof org.fidebookos.setup >/dev/null 2>&1; then
      mkdir -p "$(dirname "$FIRST_BOOT_STAMP")" 2>/dev/null || true
      : > "$FIRST_BOOT_STAMP" 2>/dev/null || true
      chmod 0644 "$FIRST_BOOT_STAMP" 2>/dev/null || true
      upsert_cfg_key OOBE_SETUP 0
      sync 2>/dev/null || true
    fi
  fi
}

apply_once() {
  [ -f "$OOBE_DIR/fx.trigger" ] && apply_live_fx
  check_started
  if [ -f "$OOBE_DIR/done.flag" ] && [ ! -f "$OOBE_DIR/apply.trigger" ]; then
    rm -f "$OOBE_DIR/done.flag"
    mark_never_again
    pm disable --user 0 org.fidebookos.setup/.SetupActivity >/dev/null 2>&1 || true
    pm disable --user 10 org.fidebookos.setup/.SetupActivity >/dev/null 2>&1 || true
    pm uninstall org.fidebookos.setup >/dev/null 2>&1 || true
    return 0
  fi
  [ -f "$OOBE_DIR/apply.trigger" ] || return 1
  rm -f "$OOBE_DIR/apply.trigger"
  [ -f "$OOBE_DIR/config.env" ] || return 0

  _dev=$(sed -n 's/^DEVICE_NAME="\([^"]*\)".*/\1/p' "$OOBE_DIR/config.env" | head -n 1 | tr -cd 'A-Za-z0-9 _.-')
  _lg=$(sed -n 's/^LIQUID_GLASS=\([01]\).*/\1/p' "$OOBE_DIR/config.env" | head -n 1)
  _mb=$(sed -n 's/^MOTION_BLUR=\([a-z0-9]*\).*/\1/p' "$OOBE_DIR/config.env" | head -n 1)
  _dark=$(sed -n 's/^DARK_MODE=\([a-z]*\).*/\1/p' "$OOBE_DIR/config.env" | head -n 1)
  _dpi=$(sed -n 's/^DENSITY=\([0-9]*\).*/\1/p' "$OOBE_DIR/config.env" | head -n 1)
  _tp=$(sed -n 's/^TOUCHPAD_FLICK=\([01]\).*/\1/p' "$OOBE_DIR/config.env" | head -n 1)
  _done=$(sed -n 's/^COMPLETE=\([01]\).*/\1/p' "$OOBE_DIR/config.env" | head -n 1)

  [ -n "$_dev" ] || _dev="FideBook"

  case "$_lg" in
    0|1) apply_liquid_glass_rros "$_lg" ;;
  esac
  case "$_mb" in
    ui|all|off) setprop persist.fidebook.motion_blur "$_mb" 2>/dev/null ;;
  esac

  settings put global device_name "$_dev" 2>/dev/null
  settings put --user 0 secure bluetooth_name "$_dev" 2>/dev/null
  settings put --user 10 secure bluetooth_name "$_dev" 2>/dev/null

  case "$_dark" in
    yes) cmd uimode night yes >/dev/null 2>&1 ;;
    no)  cmd uimode night no  >/dev/null 2>&1 ;;
  esac

  if [ "$_done" = "1" ]; then
    rm -f "$OOBE_DIR/done.flag"
    case "$_dpi" in
      120|140|160|180|200|220|240|280|320)
        wm density "$_dpi" >/dev/null 2>&1
        ;;
    esac

    upsert_cfg_key DEVICE_MODEL "\"$_dev\""
    case "$_lg" in 0|1) upsert_cfg_key LIQUID_GLASS "$_lg" ;; esac
    case "$_mb" in ui|all|off) upsert_cfg_key MOTION_BLUR "$_mb" ;; esac
    case "$_dpi" in [0-9][0-9][0-9]) upsert_cfg_key DENSITY "$_dpi" ;; esac
    case "$_tp" in 0|1) upsert_cfg_key TOUCHPAD_FLICK "$_tp" ;; esac

    mark_never_again
    pm disable --user 0 org.fidebookos.setup/.SetupActivity >/dev/null 2>&1 || true
    pm disable --user 10 org.fidebookos.setup/.SetupActivity >/dev/null 2>&1 || true
    pm uninstall org.fidebookos.setup >/dev/null 2>&1 || true
  fi
  return 0
}

if [ "${1:-}" = "--fx" ]; then
  apply_live_fx
  exit 0
elif [ "${1:-}" = "--boot" ]; then
  _want_oobe="${2:-1}"
  mkdir -p -m 0777 /data/local /data/local/tmp "$OOBE_DIR" 2>/dev/null || true
  chmod 0777 /data/local "$OOBE_DIR" 2>/dev/null || true
  chmod 01777 /data/local/tmp 2>/dev/null || true
  if [ -f /postinstall/fidebook/branding/wallpaper.jpg ] && [ ! -f /data/local/tmp/fidebook_wallpaper.jpg ]; then
    cp /postinstall/fidebook/branding/wallpaper.jpg /data/local/tmp/fidebook_wallpaper.jpg 2>/dev/null || true
    chmod 0644 /data/local/tmp/fidebook_wallpaper.jpg 2>/dev/null || true
  fi

  sleep 1
  settings put --user 0 secure user_setup_complete 1 2>/dev/null
  settings put --user 10 secure user_setup_complete 1 2>/dev/null
  settings put secure user_setup_complete 1 2>/dev/null
  settings put global device_provisioned 1 2>/dev/null
  settings put global setup_wizard_has_run 1 2>/dev/null
  settings put global force_resizable_activities 1 2>/dev/null
  settings put global enable_freeform_support 1 2>/dev/null
  settings put global enable_non_resizable_multi_window 1 2>/dev/null
  settings put global ota_disable_automatic_update 1 2>/dev/null
  settings put global auto_system_update 0 2>/dev/null
  setprop ro.setupwizard.mode DISABLED 2>/dev/null
  am start --user 10 -a android.intent.action.MAIN -c android.intent.category.HOME >/dev/null 2>&1 || true
  am start -n com.google.android.apps.nexuslauncher/.NexusLauncherActivity -a android.intent.action.MAIN -c android.intent.category.HOME >/dev/null 2>&1 || true

  _prop_done=$(getprop persist.sys.fidebook.oobe_done 2>/dev/null)
  if [ "$_want_oobe" != "0" ] \
     && [ "$_prop_done" != "1" ] \
     && [ ! -f "$MISC_DONE" ] \
     && [ ! -f "$FIRST_BOOT_STAMP" ] \
     && [ ! -f "$DONE_FILE" ] \
     && [ ! -f "$OOBE_DIR/done.flag" ]; then
    if [ -f "$SETUP_APK" ]; then
      pm uninstall org.fidebookos.setup >/dev/null 2>&1 || true
      cp "$SETUP_APK" "$SETUP_TMP_APK" 2>/dev/null && chmod 0644 "$SETUP_TMP_APK" 2>/dev/null
      pm install -r "$SETUP_TMP_APK" >/dev/null 2>&1 || true
      rm -f "$SETUP_TMP_APK" 2>/dev/null || true
    fi
    sleep 1
    am start --user 10 --windowingMode 1 -a android.intent.action.MAIN -n org.fidebookos.setup/.SetupActivity >/dev/null 2>&1 \
      || am start --windowingMode 1 -a android.intent.action.MAIN -n org.fidebookos.setup/.SetupActivity >/dev/null 2>&1 \
      || am start -n org.fidebookos.setup/.SetupActivity >/dev/null 2>&1 || true
  fi
  exit 0
elif [ "${1:-}" = "--watch" ]; then
  mkdir -p -m 0777 /data/local /data/local/tmp "$OOBE_DIR" 2>/dev/null
  chmod 0777 /data/local "$OOBE_DIR" 2>/dev/null
  chmod 01777 /data/local/tmp 2>/dev/null
  _ticks=0
  while [ ! -f "$DONE_FILE" ] && [ ! -f "$MISC_DONE" ] && [ "$_ticks" -lt 3600 ]; do
    apply_once || true
    [ -f "$DONE_FILE" ] || [ -f "$MISC_DONE" ] && break
    sleep 1
    _ticks=$((_ticks + 1))
  done
else
  apply_once || true
fi
