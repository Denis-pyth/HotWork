import { Module } from '@nestjs/common';
import { TypeOrmModule } from '@nestjs/typeorm';
import { Reading } from '../readings/reading.entity';
import { RankingService } from './ranking.service';
import { RankingController } from './ranking.controller';
import { TileService } from './tile.service';
import { TilesController } from './tiles.controller';
import { RedisProvider } from './redis.provider';

@Module({
  imports: [TypeOrmModule.forFeature([Reading])],
  controllers: [RankingController, TilesController],
  providers: [RankingService, TileService, RedisProvider],
})
export class RankingModule {}
