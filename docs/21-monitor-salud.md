# 21. Monitor de salud, vencimientos y disco

> Script **clase A/B**: solo lee endpoints HTTP(S), ejecuta `openssl`/`df` y
> escribe estado e historial en un directorio local del host. **No** modifica
> la CA, el portal, Authelia ni los certificados. Su programación en el host
> (timer systemd) es una ventana de bajo riesgo; **instalada y habilitada el
> 2026-12-17T02:46Z** (evidencia en «Programación»).

Implementación: `scripts/monitor-salud.sh`.

## Qué comprueba

- `step-ca` `:9000/health` con `status=ok`.
- Portal `/roots.pem`, `/health`, `/` (esperado `200`) y `/auth/` (`200/302`;
  `404` se informa como no desplegado).
- Uso de disco `/` con umbrales de aviso/crítico (80 % / 90 % por defecto).
- Vencimiento de certificados TLS de `ssl.ca.elalto.gob.bo:443` y de los
  archivos PEM indicados en `MONITOR_CERT_FILES`.
- Umbrales de vencimiento para certificados de vida normal: **15, 7, 3, 1 y
  0 días**. Aviso hasta 15 días; fallo a ≤7 días. (Cambio del repositorio,
  commit `fc468ae`, 2026-12-28; ver `docs/33`. Desplegado en `srv-sslpanel`
  el 2026-12-28 en `210cc93`.)
- El certificado de `ssl.ca.elalto.gob.bo:9000` es de vida corta (24 h, renovación
  automática de step-ca a 2/3 de vida). Se evalúa en horas: **WARN ≤8 h, FAIL
  ≤2 h**. Los umbrales se pueden ajustar con `MONITOR_SHORT_LIVED_ENDPOINTS`,
  `SHORT_LIVED_WARN_HOURS` y `SHORT_LIVED_FAIL_HOURS`.

## Deduplicación e historial

- Estado en `STATE_DIR/state.tsv` (por defecto
  `/var/lib/gamea-pki-monitor/state.tsv`).
- Si `NOTIFY_CMD` falla, el aviso queda en `STATE_DIR/notify-pending.log` y se
  reenvía en la siguiente ejecución.
- Historial en `STATE_DIR/history.log`.
- Una alerta se emite solo cuando el estado cambia (p. ej. de `ok` a
  `warn:15`, o de `bad` a `ok` como resuelto); no repite el mismo aviso en cada
  ejecución.
- `--dry-run` no escribe estado ni historial.

## Ejecución

```bash
cd /root/gamea-pki
sudo bash scripts/monitor-salud.sh --dry-run
sudo bash scripts/monitor-salud.sh
```

Salida y código de retorno: `0` si no hay fallos, `1` si hay al menos un
`FAIL` (la unidad systemd queda `failed` y visible en `systemctl --failed` y
journald). Los avisos `WARN` no cambian el código de salida.

## Canales de notificación

Por defecto imprime y registra en el historial (sin credenciales). Cuando
existan credenciales SMTP o Telegram verificadas, definir `NOTIFY_CMD` en un
archivo `600` (por ejemplo `/etc/gamea-pki/monitor.env`) que lea el mensaje por
stdin.

Para SMTP sin MTA local, el repositorio incluye
`scripts/notificar-smtp.py` y una plantilla
`linux/systemd/monitor.env.example`. El script usa `python3`/`smtplib`, lee el
mensaje por stdin y no imprime ni registra la contraseña. La contraseña se
guarda en un archivo aparte (`SMTP_PASSWORD_FILE`, modo `600`), no en Git:

```bash
sudo install -d -m 700 /etc/gamea-pki
sudo install -m 600 linux/systemd/monitor.env.example /etc/gamea-pki/monitor.env
sudo editor /etc/gamea-pki/monitor.env

sudo install -m 600 /dev/null /etc/gamea-pki/smtp.pass
sudo editor /etc/gamea-pki/smtp.pass

# Prueba explícita, sin esperar una alerta real
sudo bash -c 'set -a; . /etc/gamea-pki/monitor.env; set +a; \
  python3 /root/gamea-pki/scripts/notificar-smtp.py --test'
```

El script valida TLS con el almacén del sistema; no desactiva la verificación
del certificado. Si el SMTP interno usa una CA propia, instalarla en el almacén
del host. El comando de ejemplo es:

```bash
NOTIFY_CMD='python3 /root/gamea-pki/scripts/notificar-smtp.py'
```

> Mantener `NOTIFY_CMD` comentado o vacío hasta que el SMTP esté configurado y
> la prueba `--test` haya entregado el correo. Si se activa con valores de
> plantilla, el monitor intentará notificar a un host inexistente en cada
> transición de estado.

El script nunca guarda tokens ni contraseñas en el repositorio.

## Programación (instalada en host el 2026-12-17T02:46Z)

Unidades del repositorio: `linux/systemd/gamea-pki-monitor.service` y
`linux/systemd/gamea-pki-monitor.timer` (cada 6 h: 00:20, 06:20, 12:20 y 18:20,
con `RandomizedDelaySec=15m`, para detectar a tiempo fallos de renovación del
certificado de 24 h de step-ca).

**Evidencia de validación e instalación (operador en `srv-sslpanel`):**

- `git pull --ff-only`: `1605bd6..91128d5`.
- Actualización posterior del host: `git pull --ff-only` `91128d5..688d776`;
  unidades reinstaladas con `install` y `systemctl daemon-reload`; la
  descripción del timer quedó como `Monitor GAMEA PKI cada 6 h`.
- `sudo bash scripts/monitor-salud.sh --dry-run` (2026-12-17T02:46:02Z):
  `FAIL=0 WARN=1`; único aviso:
  `cert:ssl.ca.elalto.gob.bo:443 warn:30 ... (26 días restantes; umbral 30)`.
  El certificado corto `:9000` no alertó porque tenía >8 h restantes.
- `systemctl enable --now gamea-pki-monitor.timer`: creó el symlink
  `timers.target.wants/gamea-pki-monitor.timer`.
- `systemctl list-timers gamea-pki-monitor.timer`: `1 timers listed`; próxima
  ejecución observada `Thu 2026-12-17 06:33:41 UTC` (por la dispersión de
  15 min sobre las 06:20).
- Primera ejecución real del servicio (manual, 2026-12-17T02:51:36Z):
  `systemctl start gamea-pki-monitor.service` terminó con
  `status=0/SUCCESS` (unidad `oneshot` en `inactive (dead)`, comportamiento
  normal); se crearon `state.tsv` (360 B) y `history.log` (152 B), con una sola
  entrada `WARN` para `cert:ssl.ca.elalto.gob.bo:443` (26 días, umbral 30) y sin
  `FAIL`. La deduplicación evita repetir ese mismo aviso en la siguiente corrida.
- `systemctl status gamea-pki-monitor.timer`: `enabled`, `active (waiting)`;
  `systemctl --failed`: 0 unidades.
- **Primer disparo automático confirmado (2026-12-17T06:24:32Z):**
  `ExecMainStartTimestamp` y `LastTriggerUSec` coinciden; `ExecMainStatus=0`,
  `Result=success`, resumen `FAIL=0 WARN=1`. `state.tsv` y `history.log`
  conservaron la marca de las 02:51:37Z porque el estado no cambió
  (deduplicación); próximo disparo observado `12:21:18Z`.
  `systemctl --failed` vacío.

**Pendiente:** configurar `NOTIFY_CMD` cuando existan credenciales
SMTP/Telegram verificadas. No se modificó la CA ni el portal.

> **Actualización 2026-12-28:** el script del repositorio (commit `fc468ae`)
> cambió los buckets de vida normal a 15, 7, 3, 1 y 0 días (WARN ≤15, FAIL ≤7)
> para alinearlos con la renovación del portal. El host se actualizó a `210cc93`
> el 2026-12-28; `--dry-run` a las 13:32:00Z mostró `FAIL=0 WARN=0` y
> `RESUELTO (antes warn:30)`. La corrida real (`systemctl start
> gamea-pki-monitor.service`) terminó `Result=success`, `ExecMainStatus=0` y
> dejó `cert:ssl.ca.elalto.gob.bo:443 ok 2026-12-28T13:42:27Z` en `state.tsv`,
> sin `warn:30`. Las evidencias históricas con «umbral 30» corresponden al
> comportamiento anterior. Ver `docs/33` §6.

Instalación aplicada (referencia):

```bash
cd /root/gamea-pki
sudo bash scripts/monitor-salud.sh --dry-run
sudo install -m 644 linux/systemd/gamea-pki-monitor.service /etc/systemd/system/
sudo install -m 644 linux/systemd/gamea-pki-monitor.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now gamea-pki-monitor.timer
systemctl list-timers gamea-pki-monitor.timer
```

Rollback: `sudo systemctl disable --now gamea-pki-monitor.timer`, retirar las
dos unidades y `sudo systemctl daemon-reload`. No toca la CA ni el portal.
Estado de pendientes: `docs/20-pendientes.md`.
