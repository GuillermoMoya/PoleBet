// Reloj de las cuentas regresivas (p. ej. la apuesta dinamica de /carrera).
//
// useRelojServidor da la hora del servidor (reloj local + desfase) y se
// actualiza 4 veces por segundo; segundosHasta y formatoReloj convierten un
// instante ISO en el texto de la cuenta regresiva.

import { useEffect, useState } from "react";

// Segundos enteros que faltan para `iso` (redondeados hacia arriba), minimo 0.
export function segundosHasta(iso: string, ahoraServidor: number): number {
  const fin = Date.parse(iso);
  if (Number.isNaN(fin)) return 0;
  return Math.max(0, Math.ceil((fin - ahoraServidor) / 1000));
}

// 75 -> "1:15"
export function formatoReloj(segundos: number): string {
  const m = Math.floor(segundos / 60);
  const s = String(segundos % 60).padStart(2, "0");
  return `${m}:${s}`;
}

// Hora del servidor en ms, actualizada cada 250 ms. desfaseMs es lo que hay
// que sumarle al reloj local para tener la del servidor (0 = el local).
export function useRelojServidor(desfaseMs: number): number {
  const [ahora, setAhora] = useState(() => Date.now() + desfaseMs);
  useEffect(() => {
    setAhora(Date.now() + desfaseMs);
    const id = setInterval(() => setAhora(Date.now() + desfaseMs), 250);
    return () => clearInterval(id);
  }, [desfaseMs]);
  return ahora;
}
