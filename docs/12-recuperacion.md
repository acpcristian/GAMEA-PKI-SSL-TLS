# 12. Recuperación ante Desastres

1. Desplegar nuevo contenedor `smallstep/step-ca:0.30.2` con volumen `step_ca_data` limpio.
2. Descifrar el último respaldo válido: `gpg --decrypt -o step.tar.gz gamea-stepca-YYYYMMDD.tar.gz.gpg`.
3. Verificar integridad con `sha256sum -c` y restaurar el contenido en `/home/step` del volumen.
4. Reiniciar `gamea-step-ca` y validar `step ca health`.
5. En caso de compromiso de la CA intermedia, revocar/reemitir desde la CA raíz offline.
