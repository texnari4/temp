#!/usr/bin/env bash
# Создание пользователя v.ivanchikov на Ubuntu 20.04+, Arch, CentOS, Fedora, AlmaLinux 8+.
# Запуск от root: sudo bash setup-user-v.ivanchikov.sh
# Рядом со скриптом положите публичный SSH-ключ (*.pub).
# Пароль для пользователя запрашивается интерактивно (скрытый ввод, дважды для подтверждения).

set -euo pipefail

readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_NAME="$(basename "${BASH_SOURCE[0]}")"
readonly LOG_FILE="${SCRIPT_DIR}/${SCRIPT_NAME%.sh}.log"
readonly TARGET_USER="v.ivanchikov"
# Заполняется в prompt_user_password() перед chpasswd.
USER_PASSWORD=

log() {
  local ts
  ts="$(date '+%Y-%m-%d %H:%M:%S')"
  printf '[%s] %s\n' "$ts" "$*" | tee -a "$LOG_FILE"
}

die() {
  log "ERROR: $*"
  exit 1
}

require_root() {
  if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    die "Запустите от root: sudo bash ${SCRIPT_NAME}"
  fi
}

prompt_user_password() {
  local pass1 pass2
  if [[ ! -r /dev/tty ]] || [[ ! -w /dev/tty ]]; then
    die "Нужен интерактивный терминал (/dev/tty) для ввода пароля (не запускайте через неинтерактивный пайп)"
  fi
  while true; do
    printf 'Введите пароль для пользователя %s: ' "$TARGET_USER" >/dev/tty
    IFS= read -r -s pass1 </dev/tty || die "Ввод пароля прерван"
    printf '\nПовторите пароль (подтверждение): ' >/dev/tty
    IFS= read -r -s pass2 </dev/tty || die "Ввод подтверждения прерван"
    printf '\n' >/dev/tty
    if [[ -z "$pass1" ]]; then
      printf '%s\n' "Пароль не может быть пустым. Попробуйте снова." >/dev/tty
      continue
    fi
    if [[ "$pass1" != "$pass2" ]]; then
      printf '%s\n' "Пароли не совпадают. Попробуйте снова." >/dev/tty
      continue
    fi
    break
  done
  USER_PASSWORD="$pass1"
  unset pass1 pass2
  log "Пароль введён с терминала (значение в лог не записывается)"
}

find_pubkey() {
  local pub
  mapfile -t pub < <(find "$SCRIPT_DIR" -maxdepth 1 -type f -name '*.pub' 2>/dev/null | LC_ALL=C sort)
  if [[ ${#pub[@]} -eq 0 ]]; then
    die "Не найден *.pub рядом со скриптом в: $SCRIPT_DIR"
  fi
  if [[ ${#pub[@]} -gt 1 ]]; then
    log "Найдено несколько .pub; используется: ${pub[0]} (остальные игнорируются)"
  fi
  printf '%s' "${pub[0]}"
}

detect_os() {
  [[ -r /etc/os-release ]] || die "Нет /etc/os-release — неподдерживаемая система"
  # shellcheck source=/dev/null
  . /etc/os-release
  ID="${ID:-}"
  ID_LIKE="${ID_LIKE:-}"
  VERSION_ID="${VERSION_ID:-}"
  PRETTY_NAME="${PRETTY_NAME:-unknown}"
  log "ОС: ${PRETTY_NAME} (ID=$ID)"
}

ensure_packages_minimal() {
  case "$ID" in
    ubuntu|debian)
      export DEBIAN_FRONTEND=noninteractive
      apt-get update -qq || log "WARN: apt-get update не удался (сеть/репозитории)"
      apt-get install -y -qq openssh-server sudo >/dev/null || log "WARN: не удалось установить openssh-server/sudo через apt"
      ;;
    arch|archlinux)
      pacman -Sy --needed --noconfirm openssh sudo >/dev/null 2>&1 || true
      ;;
    centos|rhel|fedora|almalinux|rocky)
      if command -v dnf >/dev/null 2>&1; then
        dnf install -y openssh-server sudo >/dev/null 2>&1 || true
      elif command -v yum >/dev/null 2>&1; then
        yum install -y openssh-server sudo >/dev/null 2>&1 || true
      fi
      ;;
  esac
}

start_sshd_if_needed() {
  command -v systemctl >/dev/null 2>&1 || return 0
  if systemctl is-active sshd &>/dev/null || systemctl is-active ssh &>/dev/null; then
    return 0
  fi
  if systemctl enable --now sshd 2>/dev/null; then
    log "Включён и запущен sshd"
    return 0
  fi
  if systemctl enable --now ssh 2>/dev/null; then
    log "Включён и запущен ssh"
    return 0
  fi
  log "WARN: не удалось автоматически включить SSH — проверьте openssh-server и systemctl"
}

user_add_and_groups() {
  if id "$TARGET_USER" &>/dev/null; then
    log "Пользователь $TARGET_USER уже существует"
  else
    if ! useradd -m -s /bin/bash "$TARGET_USER" 2>/dev/null; then
      die "useradd не удался"
    fi
    log "Создан пользователь $TARGET_USER"
  fi

  case "$ID" in
    ubuntu|debian)
      usermod -aG sudo "$TARGET_USER" 2>/dev/null || true
      ;;
    arch|archlinux)
      usermod -aG wheel "$TARGET_USER" 2>/dev/null || usermod -aG sudo "$TARGET_USER" 2>/dev/null || true
      ;;
    centos|rhel|fedora|almalinux|rocky)
      usermod -aG wheel "$TARGET_USER" 2>/dev/null || true
      ;;
    *)
      if [[ " $ID_LIKE " == *" debian "* ]] || [[ " $ID_LIKE " == *" ubuntu "* ]]; then
        usermod -aG sudo "$TARGET_USER" 2>/dev/null || true
      elif [[ " $ID_LIKE " == *" rhel "* ]] || [[ " $ID_LIKE " == *" fedora "* ]]; then
        usermod -aG wheel "$TARGET_USER" 2>/dev/null || true
      fi
      ;;
  esac
}

set_user_password() {
  [[ -n "${USER_PASSWORD:-}" ]] || die "Пароль не задан — внутренняя ошибка (prompt_user_password не вызывался)"
  printf '%s:%s\n' "$TARGET_USER" "$USER_PASSWORD" | chpasswd
  unset USER_PASSWORD
  log "Пароль для $TARGET_USER установлен"
}

setup_ssh_pubkey() {
  local pubkey_path home ssh_dir
  pubkey_path="$(find_pubkey)"
  home="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
  [[ -n "$home" && -d "$home" ]] || die "Нет домашнего каталога у $TARGET_USER"

  ssh_dir="${home}/.ssh"
  install -d -m 700 -o "$TARGET_USER" -g "$TARGET_USER" "$ssh_dir"

  local auth="${ssh_dir}/authorized_keys"
  local first_line
  first_line="$(head -n1 "$pubkey_path")"
  if [[ -f "$auth" ]] && grep -qF -- "$first_line" "$auth" 2>/dev/null; then
    log "Ключ из $pubkey_path уже есть в authorized_keys"
  else
    if [[ ! -f "$auth" ]]; then
      install -m 600 -o "$TARGET_USER" -g "$TARGET_USER" /dev/null "$auth"
    fi
    cat "$pubkey_path" >>"$auth"
    chown "$TARGET_USER:$TARGET_USER" "$auth"
    chmod 600 "$auth"
    log "Добавлен SSH-ключ из: $pubkey_path"
  fi
}

setup_sudo_nopasswd() {
  local f="/etc/sudoers.d/${TARGET_USER}"
  umask 077
  printf '%s ALL=(ALL:ALL) NOPASSWD:ALL\n' "$TARGET_USER" >"$f"
  chmod 440 "$f"
  if command -v visudo >/dev/null 2>&1; then
    visudo -cf "$f" || die "Ошибка проверки sudoers: $f"
  fi
  log "Настроен sudo без пароля: $f"
}

configure_sshd_password_and_keys() {
  local dropdir="/etc/ssh/sshd_config.d"
  local drop="${dropdir}/99-${TARGET_USER}-auth.conf"
  local main_cfg="/etc/ssh/sshd_config"

  if [[ -d "$dropdir" ]] && [[ -f "$main_cfg" ]] && grep -qE '^\s*Include\s+.*/sshd_config\.d' "$main_cfg" 2>/dev/null; then
    cat >"$drop" <<'SSHDROP'
# Сгенерировано setup-user-v.ivanchikov.sh
PasswordAuthentication yes
PubkeyAuthentication yes
SSHDROP
    chmod 644 "$drop"
    log "Записан drop-in SSH: $drop"
  elif [[ -f "$main_cfg" ]]; then
    cp -a "$main_cfg" "${main_cfg}.bak.${SCRIPT_NAME}"
    sed -i -E \
      -e 's/^#?[[:space:]]*PasswordAuthentication[[:space:]]+.*/PasswordAuthentication yes/' \
      -e 's/^#?[[:space:]]*PubkeyAuthentication[[:space:]]+.*/PubkeyAuthentication yes/' \
      "$main_cfg" 2>/dev/null || true
    grep -qE '^[[:space:]]*PasswordAuthentication[[:space:]]+yes' "$main_cfg" \
      || echo 'PasswordAuthentication yes' >>"$main_cfg"
    grep -qE '^[[:space:]]*PubkeyAuthentication[[:space:]]+yes' "$main_cfg" \
      || echo 'PubkeyAuthentication yes' >>"$main_cfg"
    log "Обновлён $main_cfg (резервная копия: ${main_cfg}.bak.${SCRIPT_NAME})"
  else
    log "WARN: не найдена конфигурация sshd — настройте вход по паролю вручную"
  fi

  if command -v systemctl >/dev/null 2>&1; then
    if systemctl is-active sshd &>/dev/null; then
      systemctl try-reload-or-restart sshd 2>/dev/null && log "Перезапущена/перезагружена служба sshd" && return
    fi
    if systemctl is-active ssh &>/dev/null; then
      systemctl try-reload-or-restart ssh 2>/dev/null && log "Перезапущена/перезагружена служба ssh" && return
    fi
  fi
  if command -v service >/dev/null 2>&1; then
    service sshd restart 2>/dev/null && log "service sshd restart" && return || true
    service ssh restart 2>/dev/null && log "service ssh restart" && return || true
  fi
  log "WARN: не удалось перезапустить sshd автоматически — выполните: systemctl restart sshd || systemctl restart ssh"
}

main() {
  exec > >(tee -a "$LOG_FILE") 2>&1
  log "=== Старт $SCRIPT_NAME ==="
  require_root
  prompt_user_password
  detect_os
  ensure_packages_minimal
  start_sshd_if_needed
  user_add_and_groups
  set_user_password
  setup_ssh_pubkey
  setup_sudo_nopasswd
  configure_sshd_password_and_keys
  log "=== Готово. Лог: $LOG_FILE ==="
}

main "$@"
