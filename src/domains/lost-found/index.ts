// Public interface of the lost-found domain (found items, handing them back, the holding time).
//
// Boundary rule (docs/ARCHITECTURE.md): this file is the only way code outside
// src/domains/lost-found may reach this domain. Never import another domain's internal files,
// only its index. ESLint enforces this (see eslint.config.mjs).
export * from './schemas';
export * from './logic';
export * from './service';
