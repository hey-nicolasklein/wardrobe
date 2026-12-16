import { z } from 'zod';

export const databaseConfigSchema = z.object({
  DATABASE_URL: z.url(),
});

export type DatabaseConfig = z.infer<typeof databaseConfigSchema>;

export function readDatabaseConfig(environment: NodeJS.ProcessEnv = process.env): DatabaseConfig {
  return databaseConfigSchema.parse(environment);
}
