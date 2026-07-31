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
// 7 -> ~150m (street zoom). Add more only if a zoom band actually needs it.
const PRECISIONS = [5, 6, 7];

// Don't let one lonely bad (or lucky) sample flip a whole cell's color.
const MIN_SAMPLES_PER_CELL = 3;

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

@Injectable()
export class TileService {
  private readonly logger = new Logger(TileService.name);

  constructor(
    @InjectRepository(Reading) private readonly readingRepo: Repository<Reading>,
    @Inject(REDIS_CLIENT) private readonly redis: Redis,
  ) {}

  // This is the only place that touches Postgres for the map. Every map pan
  // by every user reads from Redis instead — see getTilesInBounds below.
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

      const winners = new Map<string, TileCarrierRow>();
      for (const row of rows) {
        if (Number(row.samplecount) < MIN_SAMPLES_PER_CELL) continue;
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
}
