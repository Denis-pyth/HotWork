import { Injectable } from '@nestjs/common';
import { InjectRepository } from '@nestjs/typeorm';
import { Repository } from 'typeorm';
import { Reading } from '../readings/reading.entity';

export interface CarrierRanking {
  carrier: string;
  avgDownloadMbps: number;
  avgUploadMbps: number;
  avgPingMs: number;
  sampleCount: number;
}

@Injectable()
export class RankingService {
  constructor(
    @InjectRepository(Reading) private readonly repo: Repository<Reading>,
  ) {}

  // NOTE: in production this result should sit behind a Redis cache keyed on
  // a rounded (lat, lng, radius) tuple — this is the hottest read path in
  // the app. Wire that in before load testing; the query below is correct
  // but uncached.
  async nearby(
    lat: number,
    lng: number,
    radiusMeters = 1000,
  ): Promise<CarrierRanking[]> {
    return this.repo.query(
      `SELECT
         carrier,
         AVG("downloadMbps")::float AS "avgDownloadMbps",
         AVG("uploadMbps")::float   AS "avgUploadMbps",
         AVG("pingMs")::float       AS "avgPingMs",
         COUNT(*)::int              AS "sampleCount"
       FROM readings
       WHERE ST_DWithin(location, ST_GeogFromText($1), $2)
         AND "createdAt" > NOW() - INTERVAL '30 days'
       GROUP BY carrier
       ORDER BY "avgDownloadMbps" DESC`,
      [`POINT(${lng} ${lat})`, radiusMeters],
    );
  }
}
