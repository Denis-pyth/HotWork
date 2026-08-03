import { Controller, Get, Post, Query } from '@nestjs/common';
import { IsIn, IsLatitude, IsLongitude, IsNumber, IsOptional } from 'class-validator';
import { Type } from 'class-transformer';
import { TileService } from './tile.service';

class TilesQueryDto {
  @Type(() => Number) @IsIn([5, 6, 7, 8]) precision: number;
  @Type(() => Number) @IsLatitude() south: number;
  @Type(() => Number) @IsLongitude() west: number;
  @Type(() => Number) @IsLatitude() north: number;
  @Type(() => Number) @IsLongitude() east: number;
}

class NearbyBestDto {
  @Type(() => Number) @IsLatitude() lat: number;
  @Type(() => Number) @IsLongitude() lng: number;
  @Type(() => Number) @IsNumber() currentMbps: number;
  @Type(() => Number) @IsOptional() @IsNumber() radius?: number;
}

@Controller('ranking')
export class TilesController {
  constructor(private readonly tileService: TileService) {}

  @Get('tiles')
  get(@Query() query: TilesQueryDto) {
    return this.tileService.getTilesInBounds(
      query.precision,
      query.south,
      query.west,
      query.north,
      query.east,
    );
  }

  @Get('nearby-best')
  nearbyBest(@Query() query: NearbyBestDto) {
    return this.tileService.findBestNearby(query.lat, query.lng, query.currentMbps, query.radius ?? 700);
  }

  @Post('tiles/recompute')
  async recompute() {
    await this.tileService.recomputeTiles();
    return { status: 'ok' };
  }
}