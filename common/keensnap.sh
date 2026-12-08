#!/bin/sh
trap cleanup HUP INT TERM EXIT
CONFIG_FILE="/opt/root/KeenSnap/config.conf"
RED='\033[1;31m'
GREEN='\033[1;32m'
CYAN='\033[0;36m'
NC='\033[0m'
USERNAME="spatiumstas"
REPO="keensnap"
SCRIPT="keensnap.sh"
KEENSNAP_DIR="/opt/root/KeenSnap"
SNAPD="keensnap-init"
SCRIPT_VERSION=""
KEENSNAP_USERAGENT="KeenSnap/$SCRIPT_VERSION"
RCI_URL="http://127.0.0.1:79/rci"
DEVICE_NAME=""
DEVICE_HW_ID=""
DEVICE_FW_VERSION=""

print_menu() {
  printf "\033c"
  printf "${CYAN}"
  cat <<'EOF'
    __ __               _____                 
   / //_/__  ___  ____ / ___/____  ____ _____ 
  / ,< / _ \/ _ \/ __ \\__ \/ __ \/ __ `/ __ \
 / /| /  __/  __/ / / /__/ / / / / /_/ / /_/ /
/_/ |_\___/\___/_/ /_/____/_/ /_/\__,_/ .___/ 
                                     /_/      

EOF
  current_drive=$(get_config_value "SELECTED_DRIVE")
  current_upload_methods=$(get_config_value "UPLOAD_METHOD")
  current_backup_content=$(get_backup_content)
  printf "${CYAN}Модель:         ${NC}%s\n" "${DEVICE_NAME} (${DEVICE_HW_ID}) | ${DEVICE_FW_VERSION}"
  if [ -n "$current_drive" ]; then
    printf "${CYAN}Накопитель:     ${NC}%s\n" "$current_drive"
  fi
  if [ -n "$current_upload_methods" ]; then
    printf "${CYAN}Отправка:       ${NC}%s\n" "$current_upload_methods"
  fi
  if [ -n "$current_backup_content" ]; then
    printf "${CYAN}Состав:         ${NC}%s\n" "$current_backup_content"
  fi
  printf "${CYAN}Версия:         ${NC}%s\n\n" "$SCRIPT_VERSION by ${USERNAME}"
  echo "1. Запустить бэкап"
  echo "2. Параметры"
  echo "3. Показать конфиг"
  echo "4. Показать логи"
  printf "\n99. Обновить скрипт\n"
  echo "00. Выход"
  echo ""
}

main_menu() {
  while true; do
    print_menu
    if ! read -r -p "Выберите действие: " choice; then
      echo ""
      exit 0
    fi
    echo ""
    choice=$(echo "$choice" | tr -d '\032' | tr -d '[A-Z]')

    if [ -z "$choice" ]; then
      continue
    fi
    case "$choice" in
    1) manual_backup ;;
    2) settings_menu ;;
    3) show_config ;;
    4) show_logs ;;
    99) script_update "interactive" ;;
    00) exit 0 ;;
    *)
      echo "Неверный выбор. Попробуйте снова."
      sleep 1
      ;;
    esac
  done
}

print_message() {
  local message="$1"
  local color="${2:-$NC}"
  local border
  border=$(printf '%0.s-' $(seq 1 $((${#message} + 2))))
  printf "${color}\n+%s+\n| %s |\n+%s+\n${NC}\n" "$border" "$message" "$border"
  sleep 2
}

exit_function() {
  echo ""
  read -n 1 -s -r -p "Для возврата нажмите любую клавишу..."
  echo ""
}

rci_curl() {
  local rci_token
  rci_token=$(get_config_value "RCI_TOKEN")
  if [ -n "$rci_token" ]; then
    curl -A "$KEENSNAP_USERAGENT" -H "X-Ndma-Tkn: $rci_token" "$@"
  else
    curl -A "$KEENSNAP_USERAGENT" "$@"
  fi
}

rci_request() {
  local endpoint="$1"
  rci_curl -s "$RCI_URL/$endpoint"
}

ndmc_cli() {
  unset LD_LIBRARY_PATH
  ndmc -c "$@"
}

load_device_info() {
  local version_output parsed
  DEVICE_NAME=""
  DEVICE_HW_ID=""
  DEVICE_FW_VERSION=""
  version_output=$(rci_request "show/version" 2>/dev/null)
  [ -n "$version_output" ] || return 0
  parsed=$(printf '%s\n' "$version_output" | jq -r '[.device // "", .hw_id // "", .release // ""] | @tsv' 2>/dev/null)
  IFS=$(printf '\t') read -r DEVICE_NAME DEVICE_HW_ID DEVICE_FW_VERSION <<EOF
$parsed
EOF
}

get_backup_content() {
  local selected=""
  local entry
  local key
  local label

  for entry in \
    "BACKUP_STARTUP_CONFIG:Startup-Config" \
    "BACKUP_FIRMWARE:Firmware" \
    "BACKUP_FULL:Full-Backup" \
    "BACKUP_AUDIT_LOG:Audit-Log" \
    "BACKUP_ENTWARE:Entware" \
    "BACKUP_WG_PRIVATE_KEY:WireGuard-Private-Key"; do
    key=${entry%%:*}
    label=${entry#*:}
    [ "$(get_config_bool "$key" "false")" = "true" ] && selected="${selected}${selected:+, }$label"
  done

  [ -n "$selected" ] && echo "$selected"
}

normalize_upload_methods() {
  printf '%s\n' "$1" | tr ',' ' ' | tr ' ' '\n' | sed '/^$/d' | awk '!seen[$0]++'
}

select_schedule() {
  local message="$1"
  local index=1
  local schedule_count=0
  local schedule_output
  local parsed_schedules
  local name desc choice
  packages_checker "jq" || return 1

  schedule_output=$(rci_request "show/sc/schedule")

  if [ -z "$schedule_output" ]; then
    print_message "Расписания не найдены" "$RED"
    return 1
  fi

  parsed_schedules=$(printf '%s\n' "$schedule_output" | jq -r '
    to_entries[]
    | [(.key // ""), (.value.description // "")]
    | @tsv
  ' 2>/dev/null)

  while IFS=$(printf '\t') read -r name desc; do
    [ -z "$name" ] && continue
    if [ -n "$desc" ]; then
      echo "$index. $name ($desc)"
    else
      echo "$index. $name"
    fi
    index=$((index + 1))
  done <<EOF
$parsed_schedules
EOF

  schedule_count=$((index - 1))
  if [ "$schedule_count" -eq 0 ]; then
    print_message "Расписания не найдены" "$RED"
    return 1
  fi
  echo "00. Назад"
  echo ""
  read -r -p "$message " choice || return 1
  choice=$(printf '%s' "$choice" | tr -d ' \n\r')
  [ "$choice" = "00" ] && return 1

  case "$choice" in
    ''|*[!0-9]*)
      print_message "Неверный выбор" "$RED"
      return 1
      ;;
  esac

  if [ "$choice" -lt 1 ] || [ "$choice" -gt "$schedule_count" ]; then
    print_message "Неверный выбор" "$RED"
    return 1
  fi

  SCHEDULE_SELECTED=$(printf '%s\n' "$parsed_schedules" | sed -n "${choice}p" | cut -f1)
  return 0
}

get_config_raw() {
  local key="$1"
  grep "^$key=" "$CONFIG_FILE" 2>/dev/null | head -n 1 | cut -d '=' -f2-
}

get_config_value() {
  local key="$1"
  local raw
  raw=$(get_config_raw "$key")
  case "$raw" in
    \"*\")
      raw=${raw#\"}
      raw=${raw%\"}
      printf '%s\n' "$raw" | awk '{
        out = ""
        len = length($0)
        for (i = 1; i <= len; i++) {
          c = substr($0, i, 1)
          if (c == "\\" && i < len) {
            n = substr($0, i + 1, 1)
            if (n == "\\" || n == "\"" || n == "$" || n == "`") {
              out = out n
              i++
              continue
            }
          }
          out = out c
        }
        print out
      }'
      ;;
    *)
      printf '%s\n' "$raw"
      ;;
  esac
}

get_config_bool() {
  local key="$1"
  local default="$2"
  local value
  value=$(get_config_raw "$key")
  case "$value" in
  true | false) echo "$value" ;;
  *) echo "$default" ;;
  esac
}

escape_config_value() {
  printf '%s\n' "$1" | awk '{
    out = ""
    len = length($0)
    for (i = 1; i <= len; i++) {
      c = substr($0, i, 1)
      if (c == "\\" || c == "\"" || c == "$" || c == "`") {
        out = out "\\" c
      } else {
        out = out c
      }
    }
    print out
  }'
}

set_config_raw() {
  local key="$1"
  local raw_value="$2"
  local tmp_file

  [ -f "$CONFIG_FILE" ] || : >"$CONFIG_FILE"
  tmp_file=$(mktemp "${CONFIG_FILE}.tmp.XXXXXX") || return 1

  if CFG_KEY="$key" CFG_VAL="$raw_value" awk '
    BEGIN {
      key = ENVIRON["CFG_KEY"]
      val = ENVIRON["CFG_VAL"]
      prefix = key "="
      plen = length(prefix)
      updated = 0
    }
    {
      sub(/\r$/, "")
      if (!updated && substr($0, 1, plen) == prefix) {
        print prefix val
        updated = 1
      } else {
        print $0
      }
    }
    END {
      if (!updated) {
        print prefix val
      }
    }
  ' "$CONFIG_FILE" >"$tmp_file"; then
    chmod 600 "$tmp_file" 2>/dev/null
    mv -f "$tmp_file" "$CONFIG_FILE"
  else
    rm -f "$tmp_file"
    return 1
  fi
}

set_config_value() {
  local key="$1"
  local escaped
  escaped=$(escape_config_value "$2")
  set_config_raw "$key" "\"$escaped\""
}

set_config_number() {
  set_config_raw "$1" "$2"
}

set_config_bool() {
  set_config_raw "$1" "$2"
}

prompt_config_value() {
  local prompt_text="$1"
  local current_value="$2"
  local allow_back="${3:-1}"
  local input

  PROMPT_RESULT="$current_value"
  read -r -p "$prompt_text (Enter = оставить, '-' = очистить): " input || return 1
  if [ "$allow_back" = "1" ] && [ "$input" = "00" ]; then
    return 1
  fi
  if [ "$input" = "-" ]; then
    PROMPT_RESULT=""
  elif [ -n "$input" ]; then
    PROMPT_RESULT="$input"
  fi
  return 0
}

format_size() {
  awk -v used="$1" -v total="$2" 'BEGIN {
    mb = 1024 * 1024
    gb = mb * 1024
    total_gb = int(total / gb * 100) / 100
    if (total < gb)
      printf "%d / %d MB", used / mb, total / mb
    else if (used < gb)
      printf "%d MB / %.2f GB", used / mb, total_gb
    else {
      used_gb = int(used / gb * 100) / 100
      printf "%.2f / %.2f GB", used_gb, total_gb
    }
  }'
}

setup_config() {
  mkdir -p "$KEENSNAP_DIR"
  if [ ! -f "$CONFIG_FILE" ]; then
    print_message "Файл конфигурации не найден. Переустановите пакет $REPO" "$RED"
    return 1
  fi

  dos2unix "$CONFIG_FILE" >/dev/null 2>&1
  chmod 600 "$CONFIG_FILE" 2>/dev/null
}

toggle_boolean_option() {
  local key="$1"
  if [ "$(get_config_bool "$key" "false")" = "true" ]; then
    set_config_bool "$key" "false"
  else
    set_config_bool "$key" "true"
  fi
}

show_config() {
  check_config || return 1
  printf "${GREEN}"
  cat "$CONFIG_FILE"
  printf "${NC}\n"
  exit_function
}

show_logs() {
  check_config || return 1
  local log_file
  log_file=$(get_config_value "LOG_FILE")
  [ -z "$log_file" ] && log_file="/opt/var/log/keensnap.log"
  if [ -f "$log_file" ]; then
    cat "$log_file"
  else
    echo "Лог-файл пока не создан"
  fi
  exit_function
}

setup_upload_method() {
  check_config || return 1
  local upload_choice choice selected_methods has_none has_method invalid
  while true; do
    printf "\033c"
    printf "Текущий способ: %s\n\n" "$(get_config_value "UPLOAD_METHOD")"
    echo "Введите номера через пробел (допустимо несколько):"
    echo "0. Без отправки"
    echo "1. Telegram"
    echo "2. Google Drive"
    echo "3. WebDAV"
    echo "00. Назад"
    echo ""
    read -r -p "Выбор: " upload_choice || return 0
    [ -z "$upload_choice" ] && return 0
    [ "$upload_choice" = "00" ] && return 0

    selected_methods=""
    has_none=0
    has_method=0
    invalid=0
    for choice in $upload_choice; do
      case "$choice" in
        0) has_none=1 ;;
        1) selected_methods="$selected_methods Telegram"; has_method=1 ;;
        2) selected_methods="$selected_methods GDrive"; has_method=1 ;;
        3) selected_methods="$selected_methods WebDAV"; has_method=1 ;;
        *) invalid=1 ;;
      esac
    done

    if [ "$invalid" -eq 1 ] || { [ "$has_none" -eq 1 ] && [ "$has_method" -eq 1 ]; }; then
      echo "Неверный выбор"
      sleep 1
      continue
    fi

    if [ "$has_none" -eq 1 ]; then
      selected_methods=""
    else
      selected_methods=$(normalize_upload_methods "$selected_methods" | awk '{ out = (out ? out "," : "") $0 } END { print out }')
    fi
    set_config_value "UPLOAD_METHOD" "$selected_methods"
  done
}

setup_telegram_settings() {
  check_config || return 1
  local current_token current_chat current_proxy_interface current_proxy_url
  echo "00. Назад"

  prompt_config_value "BOT_TOKEN" "$(get_config_value "BOT_TOKEN")" || return 0
  current_token="$PROMPT_RESULT"

  prompt_config_value "CHAT_ID" "$(get_config_value "CHAT_ID")" || return 0
  current_chat="$PROMPT_RESULT"

  prompt_config_value "PROXY_INTERFACE (например nwg0)" "$(get_config_value "PROXY_INTERFACE")" || return 0
  current_proxy_interface="$PROMPT_RESULT"

  prompt_config_value "TG_PROXY URL (например socks5://127.0.0.1:1080)" "$(get_config_value "TG_PROXY")" || return 0
  current_proxy_url="$PROMPT_RESULT"

  set_config_value "BOT_TOKEN" "$current_token"
  set_config_value "CHAT_ID" "$current_chat"
  set_config_value "PROXY_INTERFACE" "$current_proxy_interface"
  set_config_value "TG_PROXY" "$current_proxy_url"
  print_message "Параметры Telegram обновлены" "$GREEN"
}

setup_google_drive_settings() {
  check_config || return 1
  local gd_id gd_secret gd_refresh gd_folder
  echo "00. Назад"

  prompt_config_value "GD_CLIENT_ID" "$(get_config_value "GD_CLIENT_ID")" || return 0
  gd_id="$PROMPT_RESULT"

  prompt_config_value "GD_CLIENT_SECRET" "$(get_config_value "GD_CLIENT_SECRET")" || return 0
  gd_secret="$PROMPT_RESULT"

  prompt_config_value "GD_REFRESH_TOKEN" "$(get_config_value "GD_REFRESH_TOKEN")" || return 0
  gd_refresh="$PROMPT_RESULT"

  prompt_config_value "GD_FOLDER_ID" "$(get_config_value "GD_FOLDER_ID")" || return 0
  gd_folder="$PROMPT_RESULT"

  set_config_value "GD_CLIENT_ID" "$gd_id"
  set_config_value "GD_CLIENT_SECRET" "$gd_secret"
  set_config_value "GD_REFRESH_TOKEN" "$gd_refresh"
  set_config_value "GD_FOLDER_ID" "$gd_folder"
  print_message "Параметры Google Drive обновлены" "$GREEN"
}

setup_webdav_settings() {
  check_config || return 1
  local wd_url wd_username wd_password wd_insecure value
  wd_insecure=$(get_config_bool "WD_INSECURE" "false")
  echo "00. Назад"

  prompt_config_value "WD_URL (полный путь)" "$(get_config_value "WD_URL")" || return 0
  wd_url="$PROMPT_RESULT"

  prompt_config_value "WD_USERNAME" "$(get_config_value "WD_USERNAME")" || return 0
  wd_username="$PROMPT_RESULT"

  prompt_config_value "WD_PASSWORD" "$(get_config_value "WD_PASSWORD")" || return 0
  wd_password="$PROMPT_RESULT"

  read -r -p "WD_INSECURE (true/false, Enter = оставить): " value || return 0
  [ "$value" = "00" ] && return 0
  if [ -n "$value" ]; then
    case "$value" in
      true|false) wd_insecure="$value" ;;
      *) print_message "Допустимо true/false" "$RED" ;;
    esac
  fi

  set_config_value "WD_URL" "$wd_url"
  set_config_value "WD_USERNAME" "$wd_username"
  set_config_value "WD_PASSWORD" "$wd_password"
  set_config_bool "WD_INSECURE" "$wd_insecure"
  print_message "Параметры WebDAV обновлены" "$GREEN"
}

setup_rci_token() {
  local token="" answer response
  echo ""
  if [ -z "$(get_config_value "RCI_TOKEN")" ]; then
    read -r -p "Сгенерировать RCI токен автоматически? (y/n): " answer || return 1
    case "$answer" in
      y|Y)
        if response=$(ndmc_cli "authentication token generate KeenSnap" 2>/dev/null); then
          token=$(printf '%s\n' "$response" | awk '
            { sub(/\r$/, "") }
            $1 == "value:" {
              if (NF > 1) { print $2; exit }
              pending = 1
              next
            }
            pending && NF { print $1; exit }
          ')
        fi
        if [ -z "$token" ]; then
          print_message "Не удалось сгенерировать RCI токен. Введите его вручную." "$RED"
        fi
        ;;
    esac
  fi

  if [ -z "$token" ]; then
    read -r -p "Введите RCI токен (Enter = оставить, '-' = очистить): " token || return 1
  fi
  case "$token" in
    "") return 0 ;;
    -)
      set_config_value "RCI_TOKEN" "" || return 1
      load_device_info
      return 0
      ;;
    *[!A-Za-z0-9._~+/=-]*)
      print_message "Недопустимые символы в RCI токене. Настройки не изменены." "$RED"
      return 1
      ;;
  esac

  if ! curl -A "$KEENSNAP_USERAGENT" --noproxy '*' --connect-timeout 3 --max-time 10 \
    -fsS -o /dev/null -H "Accept: application/json" -H "X-Ndma-Tkn: $token" \
    "$RCI_URL/whoami"; then
    print_message "RCI токен недействителен или RCI недоступен. Настройки не изменены." "$RED"
    return 1
  fi
  if ! set_config_value "RCI_TOKEN" "$token"; then
    print_message "Не удалось сохранить RCI токен в конфигурацию." "$RED"
    return 1
  fi
  load_device_info
  print_message "RCI токен проверен и сохранён" "$GREEN"
}

setup_runtime_settings() {
  check_config || return 1
  local retain_days auto_update delete_archive setting_choice value
  while true; do
    printf "\033c"
    printf "Параметры:\n\n"
    retain_days=$(get_config_raw "RETAIN_ARCHIVES_DAYS")
    auto_update=$(get_config_raw "AUTO_UPDATE")
    delete_archive=$(get_config_raw "DELETE_LOCAL_ARCHIVE_AFTER_BACKUP")

    printf "1. AUTO_UPDATE=%s\n" "$auto_update"
    printf "2. RETAIN_ARCHIVES_DAYS=%s\n" "$retain_days"
    printf "3. DELETE_LOCAL_ARCHIVE_AFTER_BACKUP=%s\n" "$delete_archive"
    printf "4. ARCHIVE_PASSWORD=%s\n" "$(get_config_value "ARCHIVE_PASSWORD")"
    printf "5. ENTWARE_EXCLUDE=%s\n" "$(get_config_value "ENTWARE_EXCLUDE")"
    printf "6. RCI_TOKEN=%s\n" "$(get_config_value "RCI_TOKEN")"
    printf "00. Назад\n\n"
    read -r -p "Выберите параметр: " setting_choice || return 0

    case "$setting_choice" in
      00) return 0 ;;
      1) toggle_boolean_option "AUTO_UPDATE" ;;
      2)
        echo ""
        read -r -p "Введите число дней хранения архивов (0 - отключить): " value
        if echo "$value" | grep -Eq '^[0-9]+$'; then
          set_config_number "RETAIN_ARCHIVES_DAYS" "$value"
        fi
        ;;
      3) toggle_boolean_option "DELETE_LOCAL_ARCHIVE_AFTER_BACKUP" ;;
      4)
        echo ""
        if prompt_config_value "Введите пароль для архива" "$(get_config_value "ARCHIVE_PASSWORD")" 0; then
          set_config_value "ARCHIVE_PASSWORD" "$PROMPT_RESULT"
        fi
        ;;
      5)
        echo ""
        if prompt_config_value "Введите список директорий для исключения бэкапа (через пробел, например '/bin /var/log')" "$(get_config_value "ENTWARE_EXCLUDE")" 0; then
          set_config_value "ENTWARE_EXCLUDE" "$PROMPT_RESULT"
        fi
        ;;
      6) setup_rci_token ;;
      *) echo "Неверный выбор"; sleep 1 ;;
    esac
  done
}

setup_backup_content() {
  check_config || return 1
  local backup_choice
  while true; do
    printf "\033c"
    printf "Состав бэкапа:\n\n"
    echo "1. BACKUP_STARTUP_CONFIG=$(get_config_bool "BACKUP_STARTUP_CONFIG" "false")"
    echo "2. BACKUP_FIRMWARE=$(get_config_bool "BACKUP_FIRMWARE" "false")"
    echo "3. BACKUP_FULL=$(get_config_bool "BACKUP_FULL" "false")"
    echo "4. BACKUP_AUDIT_LOG=$(get_config_bool "BACKUP_AUDIT_LOG" "false")"
    echo "5. BACKUP_ENTWARE=$(get_config_bool "BACKUP_ENTWARE" "false")"
    echo "6. BACKUP_WG_PRIVATE_KEY=$(get_config_bool "BACKUP_WG_PRIVATE_KEY" "false")"
    printf "00. Назад\n\n"
    read -r -p "Выберите параметр для переключения: " backup_choice || return 0
    echo ""

    case "$backup_choice" in
      1) toggle_boolean_option "BACKUP_STARTUP_CONFIG" ;;
      2) toggle_boolean_option "BACKUP_FIRMWARE" ;;
      3) toggle_boolean_option "BACKUP_FULL" ;;
      4) toggle_boolean_option "BACKUP_AUDIT_LOG" ;;
      5) toggle_boolean_option "BACKUP_ENTWARE" ;;
      6) toggle_boolean_option "BACKUP_WG_PRIVATE_KEY" ;;
      00) break ;;
      *) echo "Неверный выбор"; sleep 1 ;;
    esac
  done
}

setup_schedule_menu() {
  check_config || return 1
  local choice
  while true; do
    printf "\033c"
    printf "Параметры расписания и накопителя:\n\n"
    printf "1. Расписание: %s\n" "$(get_config_value "SCHEDULE_NAME")"
    printf "2. Накопитель: %s\n" "$(get_config_value "SELECTED_DRIVE")"
    printf "00. Назад\n\n"
    read -r -p "Выберите параметр: " choice || return 0
    echo ""
    case "$choice" in
      00)
        return 0
        ;;
      1)
        if select_schedule "Выберите номер расписания:" && [ -n "$SCHEDULE_SELECTED" ]; then
          set_config_value "SCHEDULE_NAME" "$SCHEDULE_SELECTED"
        fi
        ;;
      2)
        if select_drive "Выберите накопитель для бэкапа:" && [ -n "$selected_drive" ]; then
          set_config_value "SELECTED_DRIVE" "$selected_drive"
        fi
        ;;
      *) echo "Неверный выбор"; sleep 1 ;;
    esac
  done
}

settings_menu() {
  check_config || return 1
  local action
  while true; do
    printf "\033c"
    printf "Параметры KeenSnap:\n\n"
    echo "1. Расписание и накопитель"
    echo "2. Способ отправки"
    echo "3. Telegram"
    echo "4. Google Drive"
    echo "5. WebDAV"
    echo "6. Состав бэкапа"
    echo "7. Автоудаление, обновления, пароль, токен"
    echo "00. Назад"
    echo ""
    read -r -p "Выберите действие: " action || return 0
    echo ""
    case "$action" in
      1) setup_schedule_menu ;;
      2) setup_upload_method ;;
      3) setup_telegram_settings ;;
      4) setup_google_drive_settings ;;
      5) setup_webdav_settings ;;
      6) setup_backup_content ;;
      7) setup_runtime_settings ;;
      00) break ;;
      *) echo "Неверный выбор"; sleep 1 ;;
    esac
  done
}

check_config() {
  if [ ! -f "$CONFIG_FILE" ]; then
    print_message "Не выполнена начальная конфигурация" "$RED"
    return 1
  fi
}

manual_backup() {
  "$KEENSNAP_DIR/$SNAPD" start manual
  exit_function
}

select_drive() {
  local message="$1"
  local media_output parsed_output
  local uuid display_name fstype total_bytes free_bytes used_bytes drive_root
  local choice folders_list folder folder_count fname folder_choice

  if ! packages_checker "jq"; then
    print_message "Не удалось установить jq" "$RED"
    return 1
  fi

  local uuids=""
  local index=2
  media_output=$(rci_request "show/media")

  if [ -z "$media_output" ]; then
    print_message "Не удалось получить список накопителей" "$RED"
    return 1
  fi
  echo "1. Встроенное хранилище"

  if ! parsed_output=$(printf '%s\n' "$media_output" | jq -r '
    to_entries[]
    | select(.value.bus != "mtd")
    | .value as $media
    | (($media.manufacturer // "") | if . != "" then . else ($media.product // "") end) as $device_name
    | ($media.partition // [])[]
    | select(.state == "MOUNTED" and ((.fstype // "" | ascii_downcase) != "swap"))
    | [
        (.uuid // ""),
        ((.label // "") | if $device_name != "" then
          $device_name + (if . != "" then " • " + . else "" end)
        elif . != "" then . else "Unknown" end),
        ((.fstype // "") | ascii_upcase),
        (.total // "0"),
        (.free // "0")
      ]
    | @tsv
  ' 2>/dev/null); then
    print_message "Не удалось обработать список накопителей" "$RED"
    return 1
  fi

  while IFS=$(printf '\t') read -r uuid display_name fstype total_bytes free_bytes; do
    [ -z "$uuid" ] && continue
    echo "$total_bytes" | grep -qE '^[0-9]+$' || total_bytes=0
    echo "$free_bytes" | grep -qE '^[0-9]+$' || free_bytes=0
    used_bytes=$((total_bytes - free_bytes))
    [ "$used_bytes" -lt 0 ] && used_bytes=0

    echo "$index. $display_name • ($fstype, $(format_size $used_bytes $total_bytes))"
    if [ -n "$uuids" ]; then
      uuids="$uuids
$uuid"
    else
      uuids="$uuid"
    fi
    index=$((index + 1))
  done <<EOF
$parsed_output
EOF
  printf "00. Назад\n\n"
  read -r -p "$message " choice || return 1
  choice=$(printf '%s' "$choice" | tr -d ' \n\r')
  if [ "$choice" = "00" ]; then
    return 1
  elif [ "$choice" = "1" ]; then
    selected_drive="/storage"
  else
    case "$choice" in
      ''|*[!0-9]*)
        print_message "Неверный выбор" "$RED"
        return 1
        ;;
    esac
    if [ "$choice" -lt 2 ]; then
      print_message "Неверный выбор" "$RED"
      return 1
    fi
    selected_drive=$(printf '%s\n' "$uuids" | sed -n "$((choice - 1))p")
    if [ -z "$selected_drive" ]; then
      print_message "Неверный выбор" "$RED"
      return 1
    fi
    selected_drive="/tmp/mnt/$selected_drive"
    drive_root="$selected_drive"

    while true; do
      echo ""
      echo "Содержимое $selected_drive:"
      folders_list=$(find "$selected_drive" -maxdepth 1 -type d 2>/dev/null | grep -Fxv "$selected_drive" | grep -v '/\.' | grep -vE '/[А-Яа-яЁё]' | sort)
      folder_count=0
      if [ -z "$folders_list" ]; then
        printf "${RED}Директория пустая ${NC}\n"
      else
        while IFS= read -r folder; do
          [ -z "$folder" ] && continue
          folder_count=$((folder_count + 1))
          fname="${folder##*/}"
          echo "$folder_count. $fname"
        done <<EOF
$folders_list
EOF
      fi
      read -r -p "Выберите папку, 0 — выбрать текущую, 00 — уровень назад: " folder_choice || return 1
      if [ -z "$folder_choice" ] || [ "$folder_choice" = "0" ]; then
        break
      elif [ "$folder_choice" = "00" ] && [ "$selected_drive" != "$drive_root" ]; then
        selected_drive=$(dirname "$selected_drive")
      elif echo "$folder_choice" | grep -Eq '^[0-9]+$' && [ "$folder_choice" -ge 1 ] && [ "$folder_choice" -le "$folder_count" ]; then
        selected_drive=$(printf '%s\n' "$folders_list" | sed -n "${folder_choice}p")
      else
        echo "Неверный выбор. Попробуйте снова."
      fi
    done
  fi
}

packages_checker() {
  local installed missing="" pkg
  installed=$(opkg list-installed 2>/dev/null)
  for pkg in "$@"; do
    if ! printf '%s\n' "$installed" | grep -q "^${pkg} - "; then
      missing="$missing $pkg"
    fi
  done
  if [ -n "$missing" ]; then
    opkg update && opkg install $missing || return 1
    echo ""
  fi
}

script_update() {
  local mode="${1:-interactive}"
  packages_checker curl tar ca-certificates wget-ssl jq
  if opkg update && opkg install "$REPO"; then
    if [ "$mode" = "silent" ]; then
      logger -p notice -t KeenSnap "Пакет обновлён в silent-режиме"
      exit 0
    fi
    print_message "Пакет обновлён" "$GREEN"
    sleep 1
    exec "$KEENSNAP_DIR/$SCRIPT"
  else
    if [ "$mode" = "silent" ]; then
      logger -p err -t KeenSnap "Ошибка при обновлении пакета"
      exit 1
    else
      print_message "Не удалось обновить пакет. Выполните обновление вручную." "$RED"
    fi
  fi
}

cleanup() {
  local rc=$?
  trap - HUP INT TERM EXIT
  pkill -P $$ 2>/dev/null
  exit "$rc"
}

if [ "$1" = "script_update" ]; then
  script_update "$2"
else
  setup_config
  load_device_info
  main_menu
fi
