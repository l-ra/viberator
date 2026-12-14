import React, { useEffect, useState } from "react";
import { createRoot } from "react-dom/client";
function App() {
  const [me, setMe] = useState<any>(null);
  useEffect(() => { fetch("/api/me").then(r => r.json()).then(setMe).catch(() => {}); }, []);
  return <main><h1>Platform app</h1><pre>{JSON.stringify(me, null, 2)}</pre>
    {me?.error && <a href="/auth/login">Login</a>}</main>;
}
createRoot(document.getElementById("root")!).render(<App />);
