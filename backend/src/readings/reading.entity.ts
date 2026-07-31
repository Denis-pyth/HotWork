import {
  Entity,
  PrimaryGeneratedColumn,
  Column,
  Index,
  CreateDateColumn,
} from 'typeorm';

export enum NetworkGeneration {
  TWO_G = '2G',
  THREE_G = '3G',
  FOUR_G = '4G',
  FIVE_G = '5G',
  WIFI = 'WIFI',
}

@Entity('readings')
@Index(['carrier', 'createdAt'])
export class Reading {
  @PrimaryGeneratedColumn('uuid')
  id: string;

  @Column()
  carrier: string; // MTN, Airtel, Glo, T2, etc.

  @Column({ type: 'enum', enum: NetworkGeneration })
  networkGeneration: NetworkGeneration;

  @Column('float')
  downloadMbps: number;

  @Column('float')
  uploadMbps: number;

  @Column('float')
  pingMs: number;

  @Column('float')
  jitterMs: number;

  // Coarse only — 7-character geohash is ~150m x 150m. We deliberately do
  // NOT store the raw lat/lng the client measured; see readings.service.ts.
  @Column({ length: 12 })
  @Index()
  geohash: string;

  // PostGIS geography point, derived from the geohash centroid — powers the
  // ST_DWithin radius queries in RankingService. GIST index for speed.
  @Column({
    type: 'geography',
    spatialFeatureType: 'Point',
    srid: 4326,
  })
  @Index({ spatial: true })
  location: string;

  @CreateDateColumn()
  createdAt: Date;
}
