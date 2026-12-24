#!/bin/sh
# Imita las dos órdenes de Tanatl para PC que usa un celular. laboratorio.sh lo instala como «tanatl».
salida=/tmp/tanatl-lab/salida
echo "Lo que escribe la terminal de la cuenta va antes de la marca."
echo "Los errores van aparte." >&2
case "$1" in
--link-phone)
  echo "ruido sin salto de línea @@tanatl:link"
  IFS= read -r pedido || exit 1
  echo '{"state":"waiting"}'
  case "$pedido" in
  *'"name":"Rechazado"'*) sleep 1; echo '{"state":"rejected"}' ;;
  *'"name":"Se cierra"'*) exit 0 ;;
  *'"name":"Espera"'*)
    # Cerrar la entrada quiere decir que el celular se fue.
    cat > /dev/null
    echo fue > "$salida/enlace-cancelado" ;;
  *)
    printf '%s\n' "$pedido" > "$salida/enlace.json"
    sleep 3
    llave=$(printf '%s' "$pedido" | sed 's/.*"key":"\([^"]*\)".*/\1/')
    printf '%s tanatl:prueba\n' "$llave" >> "$HOME/.ssh/authorized_keys"
    echo '{"state":"accepted","tmux":true,"desktop":true}' ;;
  esac ;;
--desktop-link)
  echo "@@tanatl:vnc"
  exec nc 127.0.0.1 5923 ;;
*) exit 2 ;;
esac
