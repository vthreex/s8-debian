#!/bin/sh
# Minimal udhcpc callback script for peniscommunicationsinc (pcinc)
case "$1" in
  deconfig)
    ip addr flush dev "$interface" 2>/dev/null || true
    ;;
  bound|renew)
    ip addr flush dev "$interface" 2>/dev/null || true
    if [ -n "$subnet" ]; then
      # Compute prefix length from dotted netmask
      bits=0
      OLDIFS="$IFS"; IFS=.
      for oct in $subnet; do
        case "$oct" in
          255) bits=$((bits+8)) ;;
          254) bits=$((bits+7)) ;;
          252) bits=$((bits+6)) ;;
          248) bits=$((bits+5)) ;;
          240) bits=$((bits+4)) ;;
          224) bits=$((bits+3)) ;;
          192) bits=$((bits+2)) ;;
          128) bits=$((bits+1)) ;;
        esac
      done
      IFS="$OLDIFS"
      ip addr add "${ip}/${bits}" dev "$interface"
    else
      ip addr add "${ip}/24" dev "$interface"
    fi
    if [ -n "$router" ]; then
      ip route del default dev "$interface" 2>/dev/null || true
      for r in $router; do
        ip route replace default via "$r" dev "$interface"
        break
      done
    fi
    mkdir -p /etc
    : > /etc/resolv.conf
    if [ -n "$dns" ]; then
      for d in $dns; do
        echo "nameserver $d" >> /etc/resolv.conf
      done
    fi
    echo "nameserver 1.1.1.1" >> /etc/resolv.conf
    echo "nameserver 8.8.8.8" >> /etc/resolv.conf
    ;;
esac
