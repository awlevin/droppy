export const CARRIERS = ['verizon', 'att', 'tmobile', 'uscellular', 'other'] as const;
export type Carrier = (typeof CARRIERS)[number];

/** Carriers that file FCC Broadband Data Collection coverage. */
export const FCC_CARRIERS = ['verizon', 'att', 'tmobile', 'uscellular'] as const;
export type FccCarrier = (typeof FCC_CARRIERS)[number];

export const OUTCOMES = ['ok', 'slow', 'fail', 'nopath'] as const;
export type Outcome = (typeof OUTCOMES)[number];

export const TRIGGERS = ['scheduled', 'edge', 'path'] as const;
export type Trigger = (typeof TRIGGERS)[number];

export function isCarrier(s: string): s is Carrier {
  return (CARRIERS as readonly string[]).includes(s);
}
