import { Module } from '@nestjs/common';
import { ConfigModule } from '@nestjs/config';
import { TypeOrmModule } from '@nestjs/typeorm';
import { ThrottlerModule, ThrottlerGuard } from '@nestjs/throttler';
import { ScheduleModule } from '@nestjs/schedule';
import { APP_GUARD } from '@nestjs/core';
import { ReadingsModule } from './readings/readings.module';
import { RankingModule } from './ranking/ranking.module';
import { SpeedtestModule } from './speedtest/speedtest.module';

@Module({
  imports: [
    ConfigModule.forRoot({ isGlobal: true }),

    TypeOrmModule.forRoot({
      type: 'postgres',
      url: process.env.DATABASE_URL,
      ssl: { rejectUnauthorized: false }, // Supabase requires SSL
      autoLoadEntities: true,
      synchronize: process.env.NODE_ENV !== 'production', // migrations only in prod
    }),

    // Rate limit every route by default — read endpoints get scraped too.
    ThrottlerModule.forRoot([{ ttl: 60_000, limit: 100 }]),

    // Powers the tile recomputation cron in TileService.
    ScheduleModule.forRoot(),

    ReadingsModule,
    RankingModule,
    SpeedtestModule,
  ],
  providers: [{ provide: APP_GUARD, useClass: ThrottlerGuard }],
})
export class AppModule {}
