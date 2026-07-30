import { Controller, Get } from '@nestjs/common';

@Controller('speedtest')
export class SpeedtestController {
  // The Flutter app calls this once, then talks to LibreSpeed directly.
  // Never route the actual download/upload test payload through this API —
  // that extra hop would make every measurement wrong.
  @Get('config')
  getConfig() {
    return {
      libreSpeedUrl: process.env.LIBRESPEED_URL,
    };
  }
}
