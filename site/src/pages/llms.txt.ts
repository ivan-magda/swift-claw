import type { APIRoute } from "astro";
import { llmsTxt } from "../content/markdown";

export const GET: APIRoute = () =>
  new Response(llmsTxt(), { headers: { "Content-Type": "text/plain; charset=utf-8" } });
