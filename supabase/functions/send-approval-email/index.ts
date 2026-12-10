// Keep this endpoint inert so redeploying it retires previous versions.
Deno.serve(() => Response.json(
  { error: 'This endpoint has been retired.' },
  { status: 410 },
));
