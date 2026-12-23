#!/usr/bin/env python3
"""Envía por SMTP el mensaje recibido por stdin.

Pensado para usarse como NOTIFY_CMD del monitor de salud:

    printf 'mensaje' | python3 scripts/notificar-smtp.py

También permite una prueba explícita:

    python3 scripts/notificar-smtp.py --test

Variables de entorno (sin secretos en el repositorio):
  SMTP_HOST             obligatorio
  SMTP_PORT             por defecto 587
  SMTP_ENCRYPTION       starttls | ssl | none (por defecto starttls)
  SMTP_EHLO             nombre EHLO/local_hostname opcional
  SMTP_FROM             remitente obligatorio
  SMTP_FROM_NAME        nombre visible del remitente, opcional
  SMTP_TO               destinatarios separados por coma, obligatorio
  SMTP_USERNAME         usuario SMTP, opcional
  SMTP_PASSWORD_FILE    archivo con la contraseña, recomendado
  SMTP_PASSWORD         contraseña en variable, solo si no se usa archivo
  SMTP_TIMEOUT          segundos, por defecto 15
  SMTP_SUBJECT_PREFIX   prefijo del asunto, por defecto "[GAMEA PKI] "

No imprime ni registra contraseñas. Usa la validación TLS del sistema; no
desactiva la verificación del certificado.
"""

from __future__ import annotations

import argparse
import os
import smtplib
import ssl
import sys
from email.message import EmailMessage
from email.utils import formataddr
from pathlib import Path


def env(name: str, default: str | None = None, required: bool = False) -> str:
    value = os.environ.get(name, default)
    if required and (value is None or not value.strip()):
        raise ValueError(f"falta la variable obligatoria {name}")
    return (value or "").strip()


def recipients() -> list[str]:
    raw = env("SMTP_TO", required=True)
    result = [item.strip() for item in raw.split(",") if item.strip()]
    if not result:
        raise ValueError("SMTP_TO no contiene destinatarios")
    return result


def password() -> str | None:
    path = env("SMTP_PASSWORD_FILE")
    if path:
        try:
            value = Path(path).read_text(encoding="utf-8").rstrip("\r\n")
        except OSError as exc:
            raise ValueError(f"no se pudo leer SMTP_PASSWORD_FILE: {exc}") from exc
        return value or None
    value = os.environ.get("SMTP_PASSWORD")
    return value if value else None


def build_message(text: str) -> EmailMessage:
    sender = env("SMTP_FROM", required=True)
    sender_name = env("SMTP_FROM_NAME")
    prefix = env("SMTP_SUBJECT_PREFIX", "[GAMEA PKI] ")
    first_line = next((line.strip() for line in text.splitlines() if line.strip()), "Notificación")
    subject = f"{prefix}{first_line}"[:180]

    msg = EmailMessage()
    msg["From"] = formataddr((sender_name, sender)) if sender_name else sender
    msg["To"] = ", ".join(recipients())
    msg["Subject"] = subject
    msg.set_content(text.rstrip() + "\n")
    return msg


def send(text: str) -> None:
    host = env("SMTP_HOST", required=True)
    port = int(env("SMTP_PORT", "587"))
    encryption = env("SMTP_ENCRYPTION", "starttls").lower()
    ehlo = env("SMTP_EHLO") or None
    timeout = float(env("SMTP_TIMEOUT", "15"))
    username = env("SMTP_USERNAME")
    secret = password() if username else None
    msg = build_message(text)

    if encryption not in {"starttls", "ssl", "none"}:
        raise ValueError("SMTP_ENCRYPTION debe ser starttls, ssl o none")
    if username and secret is None:
        raise ValueError(
            "SMTP_USERNAME requiere SMTP_PASSWORD_FILE o SMTP_PASSWORD con contenido"
        )

    context = ssl.create_default_context()
    if encryption == "ssl":
        client: smtplib.SMTP = smtplib.SMTP_SSL(
            host, port, timeout=timeout, context=context, local_hostname=ehlo
        )
    else:
        client = smtplib.SMTP(host, port, timeout=timeout, local_hostname=ehlo)
        client.ehlo()
        if encryption == "starttls":
            client.starttls(context=context)
            client.ehlo()

    try:
        if username:
            client.login(username, secret)
        client.send_message(msg)
    finally:
        try:
            client.quit()
        except smtplib.SMTPException:
            client.close()


def main() -> int:
    parser = argparse.ArgumentParser(description="Notificador SMTP para GAMEA PKI")
    parser.add_argument(
        "--test",
        action="store_true",
        help="envía un mensaje de prueba en lugar de leer stdin",
    )
    args = parser.parse_args()

    if args.test:
        text = (
            "Prueba de notificación SMTP de GAMEA PKI.\n"
            "Si recibe este mensaje, el canal de correo está operativo."
        )
    else:
        text = sys.stdin.read()
        if not text.strip():
            print("ERROR: no se recibió mensaje por stdin", file=sys.stderr)
            return 2

    try:
        send(text)
    except (OSError, ValueError, smtplib.SMTPException) as exc:
        print(f"ERROR SMTP: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
