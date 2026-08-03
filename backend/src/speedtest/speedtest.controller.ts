import { Controller, Get, Post, Req, Res } from '@nestjs/common';
import type { Request, Response } from 'express';

const CHUNK_SIZE = 1024 * 1024;
const MAX_DOWNLOAD_BYTES = 150 * 1024 * 1024;
const DOWNLOAD_CHUNK = Buffer.alloc(CHUNK_SIZE, 65);

@Controller('speedtest')
export class SpeedtestController {
  @Get('config')
  getConfig() {
    return { libreSpeedUrl: process.env.LIBRESPEED_URL };
  }

  @Get('ping')
  ping(@Res() res: Response) {
    res.status(200).send('pong');
  }

  @Get('download')
  download(@Res() res: Response) {
    res.set({ 'Content-Type': 'application/octet-stream', 'Cache-Control': 'no-store' });
    let sent = 0;
    let closed = false;
    res.on('close', () => { closed = true; });

    const pushChunk = () => {
      if (closed || sent >= MAX_DOWNLOAD_BYTES) {
        if (!closed) res.end();
        return;
      }
      const ok = res.write(DOWNLOAD_CHUNK);
      sent += DOWNLOAD_CHUNK.length;
      if (ok) setImmediate(pushChunk);
      else res.once('drain', pushChunk);
    };
    pushChunk();
  }

  @Post('upload')
  upload(@Req() req: Request, @Res() res: Response) {
    req.on('data', () => {});
    req.on('end', () => res.status(200).send());
  }
}
