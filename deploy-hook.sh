#!/bin/sh
set -eu

LE_DIR=/etc/letsencrypt

cp ${LE_DIR}/live/${SERVER_HOSTNAME}/privkey.pem   ${LE_DIR}/live/privkey.pem
cp ${LE_DIR}/live/${SERVER_HOSTNAME}/fullchain.pem ${LE_DIR}/live/fullchain.pem

if [ -n "${RELOAD_SERVICES:-}" ]; then
  /docker-reload.py ${RELOAD_SERVICES}
fi
