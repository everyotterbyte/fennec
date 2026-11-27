import { cronJobs } from "convex/server";
import { internal } from "./_generated/api";

const crons = cronJobs();
crons.interval("expire idle sessions and retry deletions", { minutes: 1 }, internal.deletion.sweep, {});
crons.interval("restart lost training chains", { minutes: 1 }, internal.training.kick, {});
crons.interval("delete stored audio of sessions that are gone", { hours: 1 }, internal.deletion.orphans, {});
export default crons;
