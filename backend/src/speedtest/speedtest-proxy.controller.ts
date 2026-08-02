import { Controller, Get, Post, Req, Res } from '@nestjs/common';
import type { Request, Response } from 'express';
import axios from 'axios';

@Controller('backend')
export class SpeedtestProxyController {
  private readonly libreSpeedUrl = process.env.LIBRESPEED_URL;

  @Get('empty.php')
  async pingGet(@Res() res: Response) {
    await axios.get(`${this.libreSpeedUrl}/backend/empty.php`);
    res.status(200).send();
  }

  @Post('empty.php')
  async pingPost(@Req() req: Request, @Res() res: Response) {
    await axios.post(`${this.libreSpeedUrl}/backend/empty.php`, req.body ?? Buffer.alloc(0), {
      headers: { 'Content-Type': 'application/octet-stream' },
    });
    res.status(200).send();
  }

  @Get('garbage.php')
  async garbage(@Req() req: Request, @Res() res: Response) {
    const ckSize = req.query.ckSize ?? '100';
    const upstream = await axios.get(
      `${this.libreSpeedUrl}/backend/garbage.php?ckSize=${ckSize}`,
      { responseType: 'stream' },
    );
    upstream.data.pipe(res);
  }
}