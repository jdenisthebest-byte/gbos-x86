#!/system/bin/sh
# oobe_apply.sh [--watch]: Applies settings chosen in the Material 3 FideBook Setup Wizard
# (org.fidebookos.setup) as root and enforces strict first-boot-only execution across
# /data/misc, persistent Android properties, PackageManager component state, and fidebook.cfg.

OOBE_DIR="${FIDEBOOK_OOBE_DIR:-/data/local/tmp/fidebook_oobe}"
DONE_FILE="${FIDEBOOK_OOBE_DONE:-/data/local/tmp/.fidebook_oobe_done}"
MISC_DONE="${FIDEBOOK_MISC_DONE:-/data/misc/fidebook_oobe_done}"
FIRST_BOOT_STAMP="${FIDEBOOK_FIRST_BOOT_STAMP:-/data/misc/fidebook_first_boot_done}"
PERSIST_CFG="${FIDEBOOK_PERSIST_CFG:-/postinstall/fidebook/fidebook.cfg}"
SETUP_APK="${FIDEBOOK_SETUP_APK:-/postinstall/fidebook/branding/app/FideBookSetup.apk}"
SETUP_TMP_APK="${FIDEBOOK_SETUP_TMP_APK:-/data/local/tmp/FideBookSetup.apk}"

mark_never_again() {
  setprop persist.sys.fidebook.oobe_done 1 2>/dev/null || true
  mkdir -p "$(dirname "$MISC_DONE")" 2>/dev/null || true
  : > "$MISC_DONE" 2>/dev/null || true
  : > "$FIRST_BOOT_STAMP" 2>/dev/null || true
  : > "$DONE_FILE" 2>/dev/null || true
  chmod 0644 "$DONE_FILE" "$MISC_DONE" "$FIRST_BOOT_STAMP" 2>/dev/null || true
  if [ -f "$PERSIST_CFG" ] && [ -w "$PERSIST_CFG" ]; then
    if grep -q '^#*OOBE_SETUP=' "$PERSIST_CFG" 2>/dev/null; then
      sed -i 's|^#*OOBE_SETUP=.*|OOBE_SETUP=0|' "$PERSIST_CFG" 2>/dev/null || true
    else
      echo "OOBE_SETUP=0" >> "$PERSIST_CFG" 2>/dev/null || true
    fi
    sync 2>/dev/null || true
  fi
}

check_started() {
  if [ -f "$OOBE_DIR/started.flag" ]; then
    rm -f "$OOBE_DIR/started.flag"
    mkdir -p "$(dirname "$FIRST_BOOT_STAMP")" 2>/dev/null || true
    : > "$FIRST_BOOT_STAMP" 2>/dev/null || true
    chmod 0644 "$FIRST_BOOT_STAMP" 2>/dev/null || true
    if [ -f "$PERSIST_CFG" ] && [ -w "$PERSIST_CFG" ]; then
      if grep -q '^#*OOBE_SETUP=' "$PERSIST_CFG" 2>/dev/null; then
        sed -i 's|^#*OOBE_SETUP=.*|OOBE_SETUP=0|' "$PERSIST_CFG" 2>/dev/null || true
      else
        echo "OOBE_SETUP=0" >> "$PERSIST_CFG" 2>/dev/null || true
      fi
      sync 2>/dev/null || true
    fi
  fi
}

apply_once() {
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
  _mb=$(sed -n 's/^MOTION_BLUR=\([a-z0-9]*\).*/\1/p' "$OOBE_DIR/config.env" | head -n 1)
  _dark=$(sed -n 's/^DARK_MODE=\([a-z]*\).*/\1/p' "$OOBE_DIR/config.env" | head -n 1)
  _dpi=$(sed -n 's/^DENSITY=\([0-9]*\).*/\1/p' "$OOBE_DIR/config.env" | head -n 1)
  _tp=$(sed -n 's/^TOUCHPAD_FLICK=\([01]\).*/\1/p' "$OOBE_DIR/config.env" | head -n 1)
  _done=$(sed -n 's/^COMPLETE=\([01]\).*/\1/p' "$OOBE_DIR/config.env" | head -n 1)

  [ -n "$_dev" ] || _dev="FideBook"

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

    if [ -f "$PERSIST_CFG" ] && [ -w "$PERSIST_CFG" ]; then
      sed -i "s|^#*DEVICE_MODEL=.*|DEVICE_MODEL=\"$_dev\"|" "$PERSIST_CFG" 2>/dev/null || true
      case "$_mb" in ui|all|off) sed -i "s|^#*MOTION_BLUR=.*|MOTION_BLUR=$_mb|" "$PERSIST_CFG" 2>/dev/null || true ;; esac
      case "$_dpi" in [0-9][0-9][0-9]) sed -i "s|^#*DENSITY=.*|DENSITY=$_dpi|" "$PERSIST_CFG" 2>/dev/null || true ;; esac
      case "$_tp" in 0|1) sed -i "s|^#*TOUCHPAD_FLICK=.*|TOUCHPAD_FLICK=$_tp|" "$PERSIST_CFG" 2>/dev/null || true ;; esac
    fi

    mark_never_again
    pm disable --user 0 org.fidebookos.setup/.SetupActivity >/dev/null 2>&1 || true
    pm disable --user 10 org.fidebookos.setup/.SetupActivity >/dev/null 2>&1 || true
    pm uninstall org.fidebookos.setup >/dev/null 2>&1 || true
  fi
  return 0
}

if [ "${1:-}" = "--boot" ]; then
  _want_oobe="${2:-1}"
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
    if [ -f "$SETUP_APK" ] && ! pm path org.fidebookos.setup >/dev/null 2>&1; then
      cp "$SETUP_APK" "$SETUP_TMP_APK" 2>/dev/null && chmod 0644 "$SETUP_TMP_APK" 2>/dev/null
      pm install -r "$SETUP_TMP_APK" >/dev/null 2>&1 || true
      rm -f "$SETUP_TMP_APK" 2>/dev/null || true
    fi
    sleep 1
    am start --windowingMode 1 -a android.intent.action.MAIN -n org.fidebookos.setup/.SetupActivity >/dev/null 2>&1 \
      || am start -n org.fidebookos.setup/.SetupActivity >/dev/null 2>&1 || true
  fi
  exit 0
elif [ "${1:-}" = "--watch" ]; then
  mkdir -p -m 0777 "$OOBE_DIR" 2>/dev/null
  chmod 0777 "$OOBE_DIR" 2>/dev/null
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
