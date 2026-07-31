import { Test } from '@nestjs/testing';
import { INestApplication, ValidationPipe } from '@nestjs/common';
import * as request from 'supertest';
import { AppModule } from '../src/app.module';

describe('Readings (e2e)', () => {
  let app: INestApplication;

  beforeAll(async () => {
    const moduleRef = await Test.createTestingModule({
      imports: [AppModule],
    }).compile();

    app = moduleRef.createNestApplication();
    app.useGlobalPipes(new ValidationPipe({ whitelist: true, transform: true }));
    await app.init();
  });

  afterAll(() => app.close());

  it('rejects an invalid payload (missing fields)', () => {
    return request(app.getHttpServer())
      .post('/api/readings')
      .send({ carrier: 'MTN' }) // missing required fields on purpose
      .expect(400);
  });

  it('accepts a valid reading and returns an id', () => {
    return request(app.getHttpServer())
      .post('/api/readings')
      .send({
        carrier: 'MTN',
        networkGeneration: '4G',
        downloadMbps: 12.4,
        uploadMbps: 3.1,
        pingMs: 45,
        jitterMs: 5,
        lat: 7.5183,
        lng: 4.5561, // Ile-Ife
      })
      .expect(201)
      .expect((res) => {
        expect(res.body).toHaveProperty('id');
      });
  });
});
