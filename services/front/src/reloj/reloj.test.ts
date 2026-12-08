// Pruebas del reloj de las cuentas regresivas (reloj.ts).
import { act, renderHook } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { formatoReloj, segundosHasta, useRelojServidor } from "./reloj";

const T0 = Date.parse("2026-10-11T15:00:00.000Z");
const iso = (ms: number) => new Date(ms).toISOString();

afterEach(() => vi.useRealTimers());

describe("reloj", () => {
  it("segundosHasta y formatoReloj", () => {
    expect(segundosHasta(iso(T0 + 30_000), T0)).toBe(30);
    expect(segundosHasta(iso(T0 + 29_001), T0)).toBe(30); // redondea hacia arriba
    expect(segundosHasta(iso(T0), T0 + 1)).toBe(0);
    expect(formatoReloj(75)).toBe("1:15");
    expect(formatoReloj(5)).toBe("0:05");
  });

  it("useRelojServidor suma el desfase y avanza solo", () => {
    vi.useFakeTimers();
    vi.setSystemTime(T0);
    const { result } = renderHook(() => useRelojServidor(2_000));
    expect(result.current).toBe(T0 + 2_000);
    act(() => vi.advanceTimersByTime(1_000));
    expect(result.current).toBe(T0 + 3_000);
  });
});
