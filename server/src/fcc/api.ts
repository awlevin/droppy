// Client for the FCC Broadband Data Collection public data API.
import { createWriteStream } from 'node:fs';
import { open } from 'node:fs/promises';
import { Readable } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import type { ReadableStream as WebReadableStream } from 'node:stream/web';
import type { FccCarrier } from '../model.js';
import { carrierFromName } from './coverage.js';

export const FCC_BASE_URL = 'https://bdc.fcc.gov';

/** One row of listAvailabilityData. Field presence varies, so everything is optional. */
export interface FccFileRecord {
  file_id: string | number;
  file_name?: string;
  file_type?: string;
  category?: string;
  subcategory?: string;
  technology_type?: string;
  technology_code?: string | number;
  technology_code_desc?: string;
  state_fips?: string | number;
  state_name?: string;
  provider_id?: string | number;
  provider_name?: string;
  brand_name?: string;
  speed_tier?: string;
  [key: string]: unknown;
}

export interface FccApiOptions {
  username: string;
  hashValue: string;
  baseUrl?: string;
  /** Minimum gap between calls. The API allows about 10 calls a minute. */
  minIntervalMs?: number;
  log?: (msg: string) => void;
}

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

export class FccApi {
  private lastCall = 0;
  private readonly base: string;
  private readonly minInterval: number;
  private readonly log: (msg: string) => void;

  constructor(private readonly options: FccApiOptions) {
    this.base = (options.baseUrl ?? FCC_BASE_URL).replace(/\/$/, '');
    this.minInterval = options.minIntervalMs ?? 6_500;
    this.log = options.log ?? (() => {});
  }

  /** Rate-limited GET with retries on 429, 5xx and network errors. */
  private async call(path: string): Promise<Response> {
    const maxAttempts = 6;
    for (let attempt = 1; ; attempt++) {
      const wait = this.lastCall + this.minInterval - Date.now();
      if (wait > 0) await sleep(wait);
      this.lastCall = Date.now();
      let res: Response | undefined;
      let error: unknown;
      try {
        res = await fetch(this.base + path, {
          headers: {
            username: this.options.username,
            hash_value: this.options.hashValue,
            accept: 'application/json, application/zip, */*',
            'user-agent': 'droppy-fcc-ingest/1.0',
          },
        });
      } catch (err) {
        error = err;
      }
      if (res && res.ok) return res;
      const retryable = !res || res.status === 429 || res.status >= 500;
      const detail = res ? `HTTP ${res.status} ${(await res.text().catch(() => '')).slice(0, 300)}` : String(error);
      if (!retryable || attempt >= maxAttempts) throw new Error(`FCC API ${path} failed: ${detail}`);
      const retryAfter = Number(res?.headers.get('retry-after'));
      const backoff = Number.isFinite(retryAfter) && retryAfter > 0 ? retryAfter * 1000 : 15_000 * attempt;
      this.log(`  ${path}: ${detail.slice(0, 120)}; retrying in ${Math.round(backoff / 1000)}s`);
      await sleep(backoff);
    }
  }

  private async getData<T>(path: string): Promise<T[]> {
    const res = await this.call(path);
    const body = (await res.json()) as { data?: T[]; status?: string; message?: string };
    if (!Array.isArray(body.data)) throw new Error(`FCC API ${path}: unexpected response ${JSON.stringify(body).slice(0, 300)}`);
    return body.data;
  }

  /** Latest as_of_date with availability data, e.g. "2025-06-30". */
  async latestAvailabilityDate(): Promise<string> {
    const dates = await this.getData<{ data_type?: string; as_of_date?: string }>('/api/public/map/listAsOfDates');
    const latest = dates
      .filter((d) => d.data_type === 'availability' && d.as_of_date)
      .map((d) => String(d.as_of_date).slice(0, 10))
      .sort()
      .at(-1);
    if (!latest) throw new Error('FCC API listAsOfDates returned no availability dates');
    return latest;
  }

  async listMobileHexFiles(asOf: string): Promise<FccFileRecord[]> {
    const query = 'category=Provider&subcategory=Hexagon%20Coverage&technology_type=Mobile%20Broadband';
    return this.getData<FccFileRecord>(`/api/public/map/downloads/listAvailabilityData/${asOf}?${query}`);
  }

  /** Downloads a file's zipped GeoPackage (format suffix 2) to `dest`. */
  async downloadGeoPackage(fileId: string | number, dest: string): Promise<void> {
    const res = await this.call(`/api/public/map/downloads/downloadFile/availability/${fileId}/2`);
    if (!res.body) throw new Error(`FCC download ${fileId}: empty body`);
    await pipeline(Readable.fromWeb(res.body as WebReadableStream<Uint8Array>), createWriteStream(dest));
    const fh = await open(dest, 'r');
    try {
      const head = Buffer.alloc(2);
      await fh.read(head, 0, 2, 0);
      if (head.toString('latin1') !== 'PK') throw new Error(`FCC download ${fileId}: not a zip file`);
    } finally {
      await fh.close();
    }
  }
}

export interface SelectedFile {
  record: FccFileRecord;
  /** null when the record has no provider name; rows are then attributed by brandname. */
  carrier: FccCarrier | null;
}

export interface Selection {
  selected: SelectedFile[];
  skipped: { record: FccFileRecord; reason: string }[];
}

/** Picks the GIS files for one state, 4G/5G, and the wanted carriers. */
export function selectFiles(records: FccFileRecord[], stateFips: string, carriers?: readonly FccCarrier[]): Selection {
  const stateName = STATE_NAMES[stateFips]?.toLowerCase();
  const wanted = carriers ? new Set(carriers) : null;
  const selected: SelectedFile[] = [];
  const skipped: Selection['skipped'] = [];
  for (const record of records) {
    const skip = (reason: string) => skipped.push({ record, reason });
    const fips = record.state_fips != null && record.state_fips !== '' ? String(record.state_fips).padStart(2, '0') : null;
    const name = record.state_name ? String(record.state_name).toLowerCase() : null;
    const fromFileName = /^bdc_(\d{2})_/.exec(record.file_name ?? '')?.[1] ?? null;
    const state = fips ?? fromFileName;
    if (state ? state !== stateFips : name ? name !== stateName : true) {
      skip(state || name ? 'other state' : 'no state information');
      continue;
    }
    if (record.file_type && String(record.file_type).toLowerCase() !== 'gis') {
      skip(`file_type ${record.file_type}`);
      continue;
    }
    const tech = String(record.technology_code ?? '');
    if (tech === '300' || /\b3g\b/i.test(record.technology_code_desc ?? '') || /_3G_/i.test(record.file_name ?? '')) {
      skip('3G');
      continue;
    }
    const providerName = record.provider_name ?? record.brand_name;
    const carrier = carrierFromName(providerName);
    if (providerName && !carrier) {
      skip(`provider ${providerName}`);
      continue;
    }
    if (carrier && wanted && !wanted.has(carrier)) {
      skip(`carrier ${carrier} not requested`);
      continue;
    }
    selected.push({ record, carrier });
  }
  selected.sort((a, b) => (a.carrier ?? '').localeCompare(b.carrier ?? '') || String(a.record.file_name).localeCompare(String(b.record.file_name)));
  return { selected, skipped };
}

/** State FIPS code -> name. */
export const STATE_NAMES: Record<string, string> = Object.fromEntries(
  (
    '01 Alabama|02 Alaska|04 Arizona|05 Arkansas|06 California|08 Colorado|09 Connecticut|10 Delaware|' +
    '11 District of Columbia|12 Florida|13 Georgia|15 Hawaii|16 Idaho|17 Illinois|18 Indiana|19 Iowa|' +
    '20 Kansas|21 Kentucky|22 Louisiana|23 Maine|24 Maryland|25 Massachusetts|26 Michigan|27 Minnesota|' +
    '28 Mississippi|29 Missouri|30 Montana|31 Nebraska|32 Nevada|33 New Hampshire|34 New Jersey|' +
    '35 New Mexico|36 New York|37 North Carolina|38 North Dakota|39 Ohio|40 Oklahoma|41 Oregon|' +
    '42 Pennsylvania|44 Rhode Island|45 South Carolina|46 South Dakota|47 Tennessee|48 Texas|49 Utah|' +
    '50 Vermont|51 Virginia|53 Washington|54 West Virginia|55 Wisconsin|56 Wyoming|60 American Samoa|' +
    '66 Guam|69 Northern Mariana Islands|72 Puerto Rico|78 U.S. Virgin Islands'
  )
    .split('|')
    .map((entry) => [entry.slice(0, 2), entry.slice(3)]),
);
