import {
  IsEnum,
  IsLatitude,
  IsLongitude,
  IsNumber,
  IsString,
  Min,
} from 'class-validator';
import { NetworkGeneration } from './reading.entity';

export class CreateReadingDto {
  @IsString()
  carrier: string;

  @IsEnum(NetworkGeneration)
  networkGeneration: NetworkGeneration;

  @IsNumber() @Min(0) downloadMbps: number;
  @IsNumber() @Min(0) uploadMbps: number;
  @IsNumber() @Min(0) pingMs: number;
  @IsNumber() @Min(0) jitterMs: number;

  // Precise coords arrive here transiently and are never persisted as-is —
  // ReadingsService reduces them to a coarse geohash before storage.
  @IsLatitude()
  lat: number;

  @IsLongitude()
  lng: number;
}
