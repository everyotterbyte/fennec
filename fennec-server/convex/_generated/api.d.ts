/* eslint-disable */
/**
 * Generated `api` utility.
 *
 * THIS CODE IS AUTOMATICALLY GENERATED.
 *
 * To regenerate, run `npx convex dev`.
 * @module
 */

import type * as app from "../app.js";
import type * as auth from "../auth.js";
import type * as crons from "../crons.js";
import type * as deletion from "../deletion.js";
import type * as flags from "../flags.js";
import type * as http from "../http.js";
import type * as lib from "../lib.js";
import type * as review from "../review.js";
import type * as settings from "../settings.js";
import type * as store from "../store.js";
import type * as trainer from "../trainer.js";
import type * as training from "../training.js";
import type * as updates from "../updates.js";
import type * as validate from "../validate.js";
import type * as web from "../web.js";

import type {
  ApiFromModules,
  FilterApi,
  FunctionReference,
} from "convex/server";

declare const fullApi: ApiFromModules<{
  app: typeof app;
  auth: typeof auth;
  crons: typeof crons;
  deletion: typeof deletion;
  flags: typeof flags;
  http: typeof http;
  lib: typeof lib;
  review: typeof review;
  settings: typeof settings;
  store: typeof store;
  trainer: typeof trainer;
  training: typeof training;
  updates: typeof updates;
  validate: typeof validate;
  web: typeof web;
}>;

/**
 * A utility for referencing Convex functions in your app's public API.
 *
 * Usage:
 * ```js
 * const myFunctionReference = api.myModule.myFunction;
 * ```
 */
export declare const api: FilterApi<
  typeof fullApi,
  FunctionReference<any, "public">
>;

/**
 * A utility for referencing Convex functions in your app's internal API.
 *
 * Usage:
 * ```js
 * const myFunctionReference = internal.myModule.myFunction;
 * ```
 */
export declare const internal: FilterApi<
  typeof fullApi,
  FunctionReference<any, "internal">
>;

export declare const components: {};
