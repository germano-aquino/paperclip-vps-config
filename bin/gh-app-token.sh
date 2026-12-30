#!/usr/bin/env bash
# gh-app-token — imprime um token de instalação do GitHub App (válido por 1 hora).
#
# Lê do ambiente ou, se faltar, de /etc/gh-app.conf:
#   GITHUB_APP_ID               ID do app
#   GITHUB_APP_INSTALLATION_ID  ID da instalação no repositório
#   GITHUB_APP_KEY_FILE         caminho da private key (.pem), montada só leitura
#
# Uso:
#   gh-app-token            -> imprime o token
#   gh-app-token git        -> modo "credential helper" do git

set -euo pipefail

# Os agentes do Paperclip rodam com ambiente limpo: se as variáveis não
# vierem do ambiente, lê do arquivo de configuração (montado só leitura).
CONF_FILE="${GITHUB_APP_CONF:-/etc/gh-app.conf}"
if [[ -z "${GITHUB_APP_ID:-}" || -z "${GITHUB_APP_INSTALLATION_ID:-}" || -z "${GITHUB_APP_KEY_FILE:-}" ]] && [[ -r "$CONF_FILE" ]]; then
  # shellcheck disable=SC1090
  . "$CONF_FILE"
fi

: "${GITHUB_APP_ID:?defina GITHUB_APP_ID}"
: "${GITHUB_APP_INSTALLATION_ID:?defina GITHUB_APP_INSTALLATION_ID}"
: "${GITHUB_APP_KEY_FILE:?defina GITHUB_APP_KEY_FILE}"

CACHE="${TMPDIR:-/tmp}/.gh-app-token.${GITHUB_APP_INSTALLATION_ID}"

b64url() { openssl base64 -e -A | tr '+/' '-_' | tr -d '='; }

gerar_token() {
  local now iat exp header payload sig jwt resp token
  now=$(date +%s)
  iat=$((now - 60))
  exp=$((now + 540))
  header=$(printf '{"alg":"RS256","typ":"JWT"}' | b64url)
  payload=$(printf '{"iat":%d,"exp":%d,"iss":"%s"}' "$iat" "$exp" "$GITHUB_APP_ID" | b64url)
  sig=$(printf '%s.%s' "$header" "$payload" | openssl dgst -sha256 -sign "$GITHUB_APP_KEY_FILE" | b64url)
  jwt="${header}.${payload}.${sig}"

  resp=$(curl -fsS -X POST \
    -H "Authorization: Bearer ${jwt}" \
    -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" \
    "https://api.github.com/app/installations/${GITHUB_APP_INSTALLATION_ID}/access_tokens")

  token=$(printf '%s' "$resp" | jq -r '.token // empty')
  [[ -n "$token" ]] || { echo "gh-app-token: falha ao obter token" >&2; exit 1; }

  # guarda por 50 minutos (o token vale 60), só para o usuário atual
  ( umask 077; printf '%s %s\n' "$((now + 3000))" "$token" > "$CACHE" )
  printf '%s' "$token"
}

obter_token() {
  if [[ -f "$CACHE" ]]; then
    local validade token
    read -r validade token < "$CACHE" || true
    if [[ -n "${validade:-}" && "$(date +%s)" -lt "$validade" && -n "${token:-}" ]]; then
      printf '%s' "$token"
      return
    fi
  fi
  gerar_token
}

if [[ "${1:-}" == "git" ]]; then
  # protocolo de credential helper: só responde a "get"
  [[ "${2:-get}" == "get" ]] || exit 0
  printf 'username=x-access-token\npassword=%s\n' "$(obter_token)"
else
  obter_token
  echo
fi