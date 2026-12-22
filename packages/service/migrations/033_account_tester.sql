-- Testers may pick medium or high image quality. Everyone else generates at
-- low quality, which the credit prices are calculated for.
ALTER TABLE accounts ADD COLUMN tester boolean NOT NULL DEFAULT false;
