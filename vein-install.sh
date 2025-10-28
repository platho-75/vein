#!/usr/bin/env bash
set -euo pipefail

### ====== Konfigurierbare Variablen ======
VEIN_USER="vein"                       # Systemuser, unter dem der Server läuft
VEIN_HOME="/home/${VEIN_USER}"
STEAMCMD_DIR="/opt/steamcmd"           # SteamCMD Installationspfad
VEIN_DIR="/opt/vein-server"            # Zielpfad für VEIN Server
SERVICE_NAME="vein"
GAME_PORT="7777/udp"                   # Spielport (UDP)
QUERY_PORT="27015/udp"                 # Steam Query Port (UDP)
APP_ID="2131400"                       # VEIN Dedicated Server AppID (Steam)
BRANCH=""                              # z.B. "-beta experimental" oder leer für stable
AUTO_UFW="yes"                         # "yes" öffnet die Ports in UFW, wenn vorhanden

### ====== Root-Check ======
if [[ $EUID -ne 0 ]]; then
  echo "Bitte als root oder via sudo ausführen."
  exit 1
fi

### ====== Pakete & Voraussetzungen ======
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends ca-certificates curl tar gzip lib32gcc-s1 libc6-i386 file
update-ca-certificates

### ====== Systemuser anlegen (falls nicht vorhanden) ======
if ! id -u "${VEIN_USER}" >/dev/null 2>&1; then
  useradd -m -d "${VEIN_HOME}" -s /bin/bash "${VEIN_USER}"
fi

### ====== Verzeichnisse anlegen ======
mkdir -p "${STEAMCMD_DIR}" "${VEIN_DIR}"
chown -R "${VEIN_USER}:${VEIN_USER}" "${VEIN_HOME}"
chown -R "${VEIN_USER}:${VEIN_USER}" "${STEAMCMD_DIR}" "${VEIN_DIR}"

### ====== SteamCMD installieren ======
STEAMCMD_TGZ="/tmp/steamcmd_linux.tar.gz"
curl -fL "https://steamcdn-a.akamaihd.net/client/installer/steamcmd_linux.tar.gz" -o "${STEAMCMD_TGZ}"
tar -xzf "${STEAMCMD_TGZ}" -C "${STEAMCMD_DIR}"
rm -f "${STEAMCMD_TGZ}"
chown -R "${VEIN_USER}:${VEIN_USER}" "${STEAMCMD_DIR}"

### ====== VEIN-Server herunterladen/validieren ======
# Hinweis: Download & Validierung als VEIN_USER ausführen
if [[ -z "${BRANCH}" ]]; then
  su - "${VEIN_USER}" -c "cd ${STEAMCMD_DIR} && ./steamcmd.sh +force_install_dir ${VEIN_DIR} +login anonymous +app_update ${APP_ID} validate +quit"
else
  su - "${VEIN_USER}" -c "cd ${STEAMCMD_DIR} && ./steamcmd.sh +force_install_dir ${VEIN_DIR} +login anonymous +app_update ${APP_ID} ${BRANCH} validate +quit"
fi

### ====== steamclient.so Symlink (Linux erfordert dies oft) ======
# Unreal/Steam erwartet steamclient.so unter ~/.steam/sdk64
mkdir -p "${VEIN_HOME}/.steam/sdk64"
# typische Quelle innerhalb von SteamCMD:
if [[ -f "${STEAMCMD_DIR}/linux64/steamclient.so" ]]; then
  ln -sf "${STEAMCMD_DIR}/linux64/steamclient.so" "${VEIN_HOME}/.steam/sdk64/steamclient.so"
else
  # Fallback: manchmal liegt sie in ~/.local/share/Steam/steamcmd/linux64
  if [[ -f "${VEIN_HOME}/.local/share/Steam/steamcmd/linux64/steamclient.so" ]]; then
    ln -sf "${VEIN_HOME}/.local/share/Steam/steamcmd/linux64/steamclient.so" "${VEIN_HOME}/.steam/sdk64/steamclient.so"
  fi
fi
chown -R "${VEIN_USER}:${VEIN_USER}" "${VEIN_HOME}/.steam"

### ====== systemd Service erstellen ======
SERVICE_FILE="/etc/systemd/system/${SERVICE_NAME}.service"
cat > "${SERVICE_FILE}" <<EOF
[Unit]
Description=VEIN Dedicated Server
After=network-online.target
Wants=network-online.target

[Service]
User=${VEIN_USER}
Group=${VEIN_USER}
Type=simple
WorkingDirectory=${VEIN_DIR}
ExecStart=${VEIN_DIR}/VeinServer.sh -log
Restart=on-failure
RestartSec=5
LimitNOFILE=524288

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable "${SERVICE_NAME}"

### ====== UFW-Regeln optional hinzufügen ======
if command -v ufw >/dev/null 2>&1 && [[ "${AUTO_UFW}" == "yes" ]]; then
  ufw allow "${GAME_PORT}" || true
  ufw allow "${QUERY_PORT}" || true
fi

### ====== Update-Skript ablegen ======
UPDATE_SCRIPT="/usr/local/bin/${SERVICE_NAME}-update"
cat > "${UPDATE_SCRIPT}" <<'EOS'
#!/usr/bin/env bash
set -euo pipefail
SERVICE_NAME="vein"
VEIN_USER="vein"
STEAMCMD_DIR="/opt/steamcmd"
VEIN_DIR="/opt/vein-server"
APP_ID="2131400"
BRANCH=""   # optional: z.B. "-beta experimental"

echo "-> Stoppe Service ..."
systemctl stop "${SERVICE_NAME}" || true

echo "-> Aktualisiere Serverdateien ..."
if [[ -z "${BRANCH}" ]]; then
  su - "${VEIN_USER}" -c "cd ${STEAMCMD_DIR} && ./steamcmd.sh +force_install_dir ${VEIN_DIR} +login anonymous +app_update ${APP_ID} validate +quit"
else
  su - "${VEIN_USER}" -c "cd ${STEAMCMD_DIR} && ./steamcmd.sh +force_install_dir ${VEIN_DIR} +login anonymous +app_update ${APP_ID} ${BRANCH} validate +quit"
fi

echo "-> Starte Service ..."
systemctl start "${SERVICE_NAME}"
echo "Fertig. 'systemctl status ${SERVICE_NAME}' für Status ansehen."
EOS
chmod +x "${UPDATE_SCRIPT}"

### ====== Erster Start ======
systemctl start "${SERVICE_NAME}"

echo
echo "=============================================================="
echo " VEIN Server wurde installiert und gestartet. Mmmh… läuft 😘"
echo "--------------------------------------------------------------"
echo "Service-Name:  ${SERVICE_NAME}"
echo "Server-Pfad:   ${VEIN_DIR}"
echo "SteamCMD-Pfad: ${STEAMCMD_DIR}"
echo "User:          ${VEIN_USER}"
echo
echo "Wichtige Ports (öffne/weiterleite im Router/Firewall):"
echo " - Spiel:   ${GAME_PORT}"
echo " - Query:   ${QUERY_PORT}"
echo
echo "Logs ansehen:       journalctl -u ${SERVICE_NAME} -f"
echo "Status prüfen:      systemctl status ${SERVICE_NAME}"
echo "Server stoppen:     systemctl stop ${SERVICE_NAME}"
echo "Server starten:     systemctl start ${SERVICE_NAME}"
echo "Server neustarten:  systemctl restart ${SERVICE_NAME}"
echo "Update einspielen:  ${UPDATE_SCRIPT}"
echo
echo "Konfigs (nach erstem Start angelegt):"
echo "  ${VEIN_DIR}/Vein/Saved/Config/LinuxServer/"
echo "  -> dort Servername, Sichtbarkeit, Slots etc. anpassen."
echo "=============================================================="
