import { Controller, Get, Query } from '@nestjs/common';
import { IsLatitude, IsLongitude, IsOptional, IsPositive } from 'class-validator';
import { Type } from 'class-transformer';
import { RankingService } from './ranking.service';

class NearbyQueryDto {
  @Type(() => Number) @IsLatitude() lat: number;
  @Type(() => Number) @IsLongitude() lng: number;
  @Type(() => Number) @IsOptional() @IsPositive() radiusMeters?: number;
}

@Controller('ranking')
export class RankingController {
  constructor(private readonly rankingService: RankingService) {}

  @Get('nearby')
  nearby(@Query() query: NearbyQueryDto) {
    return this.rankingService.nearby(query.lat, query.lng, query.radiusMeters);
  }
}
