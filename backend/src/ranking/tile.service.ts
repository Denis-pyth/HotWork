import { Inject, Injectable, Logger } from '@nestjs/common';
import { InjectRepository } from '@nestjs/typeorm';
import { Repository } from 'typeorm';
import { Cron } from '@nestjs/schedule';
import * as ngeohash from 'ngeohash';
import Redis from 'ioredis';
import { Reading } from '../readings/reading.entity';
import { REDIS_CLIENT } from './redis.provider';

// Geohash precisions we pre-bake, matched to rough map zoom bands:
// 5 -> ~4.9km cells (city-wide zoom), 6 -> ~1.2km (district zoom),
// 7 -> ~150m (street zoom), 8 -> ~38m x 19m (close-up / "which building").
const PRECISIONS = [5, 6, 7, 8];

// Finer cells naturally get fewer samples each — requiring 3 samples at
// precision 8 would mean most of the map never renders on a young dataset.
// Relax the threshold as cells get smaller.
function minSamplesForPrecision(precision: number): number {
  if (precision >= 8) return 1;
  if (precision === 7) return 2;
  return 3;
}

interface TileCarrierRow {
  cell: string;
  carrier: string;
  avgdownload: string;
  avgupload: string;
  avgping: string;
  samplecount: string;
}

export interface TileResult {
  geohash: string;
  bounds: { south: number; west: number; north: number; east: number };
  carrier: string;
  avgDownloadMbps: number;
  avgUploadMbps: number;
  avgPingMs: number;
  sampleCount: number;
  updatedAt: string;
}

export interface NearbyBestResult {
  lat: number;
  lng: number;
  carrier: string;
  downloadMbps: number;
  distanceMeters: number;
}

@Injectable()
export class TileService {
  private readonly logger = new Logger(TileService.name);

  constructor(
    @InjectRepository(Reading) private readonly readingRepo: Repository<Reading>,
    @Inject(REDIS_CLIENT) private readonly redis: Redis,
  ) {}

  // This is the only place that touches Postgres for the heatmap. Every map
  // pan by every user reads from Redis instead — see getTilesInBounds below.
  @Cron('*/10 * * * *')
  async recomputeTiles(): Promise<void> {
    for (const precision of PRECISIONS) {
      const rows: TileCarrierRow[] = await this.readingRepo.query(
        `SELECT
           ST_GeoHash(location::geometry, $1) AS cell,
           carrier,
           AVG("downloadMbps")::float AS avgdownload,
           AVG("uploadMbps")::float   AS avgupload,
           AVG("pingMs")::float       AS avgping,
           COUNT(*)::int              AS samplecount
         FROM readings
         WHERE "createdAt" > NOW() - INTERVAL '30 days'
         GROUP BY cell, carrier`,
        [precision],
      );

      const minSamples = minSamplesForPrecision(precision);
      const winners = new Map<string, TileCarrierRow>();
      for (const row of rows) {
        if (Number(row.samplecount) < minSamples) continue;
        const current = winners.get(row.cell);
        if (!current || Number(row.avgdownload) > Number(current.avgdownload)) {
          winners.set(row.cell, row);
        }
      }

      const key = `tiles:${precision}`;
      const pipeline = this.redis.pipeline();
      pipeline.del(key);
      const updatedAt = new Date().toISOString();
      for (const [cell, row] of winners) {
        pipeline.hset(
          key,
          cell,
          JSON.stringify({
            carrier: row.carrier,
            avgDownloadMbps: Number(row.avgdownload),
            avgUploadMbps: Number(row.avgupload),
            avgPingMs: Number(row.avgping),
            sampleCount: Number(row.samplecount),
            updatedAt,
          }),
        );
      }
      await pipeline.exec();
      this.logger.log(`Recomputed ${winners.size} tiles at precision ${precision}`);
    }
  }

  // Reads only ever hit Redis — this is the hot path every map user calls
  // on every pan/zoom, so it must never fall through to Postgres.
  async getTilesInBounds(
    precision: number,
    south: number,
    west: number,
    north: number,
    east: number,
  ): Promise<TileResult[]> {
    const key = `tiles:${precision}`;
    const all = await this.redis.hgetall(key);

    const results: TileResult[] = [];
    for (const [cell, json] of Object.entries(all)) {
      const bbox = ngeohash.decode_bbox(cell); // [minlat, minlon, maxlat, maxlon]
      const [cellSouth, cellWest, cellNorth, cellEast] = bbox;

      const intersects =
        cellWest <= east && cellEast >= west && cellSouth <= north && cellNorth >= south;
      if (!intersects) continue;

      const parsed = JSON.parse(json);
      results.push({
        geohash: cell,
        bounds: { south: cellSouth, west: cellWest, north: cellNorth, east: cellEast },
        ...parsed,
      });
    }
    return results;
  }

  // True spatial radius search against raw readings — not tied to the
  // fixed geohash grid used for heatmap tiles. This is what makes "a test
  // 5m away" findable even if it falls on the other side of a tile
  // boundary. Tries a meaningful improvement first, falls back to any
  // improvement at all.
  async findBestNearby(
    lat: number,
    lng: number,
    currentMbps: number,
    radiusMeters = 700,
  ): Promise<NearbyBestResult | null> {
    const query = async (minMbps: number) => {
      return this.readingRepo.query(
        `SELECT
           "downloadMbps" AS downloadmbps,
           carrier,
           ST_Y(location::geometry) AS lat,
           ST_X(location::geometry) AS lng,
           ST_Distance(location, ST_SetSRID(ST_MakePoint($2, $1), 4326)::geography) AS distancemeters
         FROM readings
         WHERE "createdAt" > NOW() - INTERVAL '30 days'
           AND ST_DWithin(location, ST_SetSRID(ST_MakePoint($2, $1), 4326)::geography, $3)
           AND "downloadMbps" > $4
         ORDER BY distancemeters ASC
         LIMIT 1`,
        [lat, lng, radiusMeters, minMbps],
      );
    };

    let rows = await query(currentMbps + 1); // meaningful improvement first
    if (rows.length === 0) rows = await query(currentMbps + 0.1); // any improvement
    if (rows.length === 0) return null;

    const r = rows[0];
    return {
      lat: Number(r.lat),
      lng: Number(r.lng),
      carrier: r.carrier,
      downloadMbps: Number(r.downloadmbps),
      distanceMeters: Number(r.distancemeters),
    };
  }
}