import { Module } from '@nestjs/common';
import { SpeedtestController } from './speedtest.controller';

@Module({
  controllers: [SpeedtestController],
})
export class SpeedtestModule {}
