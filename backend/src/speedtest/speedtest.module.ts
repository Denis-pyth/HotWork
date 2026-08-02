import { Module } from '@nestjs/common';
import { SpeedtestController } from './speedtest.controller';
import { SpeedtestProxyController } from './speedtest-proxy.controller';

@Module({
  controllers: [SpeedtestController, SpeedtestProxyController],
})
export class SpeedtestModule {}
