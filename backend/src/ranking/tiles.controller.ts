import { Controller, Get, Post, Query } from '@nestjs/common';
import { IsIn, IsLatitude, IsLongitude } from 'class-validator';
import { Type } from 'class-transformer';
import { TileService } from './tile.service';

class TilesQueryDto {
  @Type(() => Number) @IsIn([5, 6, 7, 8]) precision: number;
  @Type(() => Number) @IsLatitude() south: number;
  @Type(() => Number) @IsLongitude() west: number;
  @Type(() => Number) @IsLatitude() north: number;
  @Type(() => Number) @IsLongitude() east: number;
}

@Controller('ranking/tiles')
export class TilesController {
  constructor(private readonly tileService: TileService) {}

  @Get()
  get(@Query() query: TilesQueryDto) {
    return this.tileService.getTilesInBounds(
      query.precision,
      query.south,
      query.west,
      query.north,
      query.east,
    );
  }

  @Post('recompute')
  async recompute() {
    await this.tileService.recomputeTiles();
    return { status: 'ok' };
  }
}