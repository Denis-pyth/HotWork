import { MigrationInterface, QueryRunner } from 'typeorm';

export class InitialSchema1722618000000 implements MigrationInterface {
  name = 'InitialSchema1722618000000';

  public async up(queryRunner: QueryRunner): Promise<void> {
    await queryRunner.query(`CREATE EXTENSION IF NOT EXISTS postgis;`);
    await queryRunner.query(`CREATE EXTENSION IF NOT EXISTS pgcrypto;`);

    await queryRunner.query(`
      CREATE TYPE "readings_networkgeneration_enum" AS ENUM ('2G', '3G', '4G', '5G', 'WIFI');
    `);

    await queryRunner.query(`
      CREATE TABLE "readings" (
        "id" uuid NOT NULL DEFAULT gen_random_uuid(),
        "carrier" character varying NOT NULL,
        "networkGeneration" "readings_networkgeneration_enum" NOT NULL,
        "downloadMbps" double precision NOT NULL,
        "uploadMbps" double precision NOT NULL,
        "pingMs" double precision NOT NULL,
        "jitterMs" double precision NOT NULL,
        "geohash" character varying(12) NOT NULL,
        "location" geography(Point,4326) NOT NULL,
        "createdAt" TIMESTAMP NOT NULL DEFAULT now(),
        CONSTRAINT "PK_readings_id" PRIMARY KEY ("id")
      );
    `);

    await queryRunner.query(`
      CREATE INDEX "IDX_readings_carrier_createdAt" ON "readings" ("carrier", "createdAt");
    `);
    await queryRunner.query(`
      CREATE INDEX "IDX_readings_geohash" ON "readings" ("geohash");
    `);
    await queryRunner.query(`
      CREATE INDEX "IDX_readings_location" ON "readings" USING GIST ("location");
    `);
  }

  public async down(queryRunner: QueryRunner): Promise<void> {
    await queryRunner.query(`DROP TABLE "readings";`);
    await queryRunner.query(`DROP TYPE "readings_networkgeneration_enum";`);
  }
}