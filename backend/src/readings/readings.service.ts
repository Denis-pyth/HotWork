import { Injectable } from '@nestjs/common';
import { InjectRepository } from '@nestjs/typeorm';
import { Repository } from 'typeorm';
import * as ngeohash from 'ngeohash';
import { Reading } from './reading.entity';
import { CreateReadingDto } from './create-reading.dto';

const GEOHASH_PRECISION = 7; // ~150m x 150m cells — coarse by design

@Injectable()
export class ReadingsService {
  constructor(
    @InjectRepository(Reading) private readonly repo: Repository<Reading>,
  ) {}

  async create(dto: CreateReadingDto): Promise<{ id: string }> {
    // Snap to a coarse cell immediately. dto.lat/dto.lng go out of scope
    // after this line — they are never written to the database.
    const geohash = ngeohash.encode(dto.lat, dto.lng, GEOHASH_PRECISION);
    const centroid = ngeohash.decode(geohash);

    const result = await this.repo.query(
      `INSERT INTO readings
         (carrier, "networkGeneration", "downloadMbps", "uploadMbps", "pingMs", "jitterMs", geohash, location)
       VALUES ($1, $2, $3, $4, $5, $6, $7, ST_GeogFromText($8))
       RETURNING id`,
      [
        dto.carrier,
        dto.networkGeneration,
        dto.downloadMbps,
        dto.uploadMbps,
        dto.pingMs,
        dto.jitterMs,
        geohash,
        `POINT(${centroid.longitude} ${centroid.latitude})`,
      ],
    );

    return { id: result[0].id };
  }
}
