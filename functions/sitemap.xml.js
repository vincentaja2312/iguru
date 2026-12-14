export async function onRequestGet({env}) {
 const base=env.SUPABASE_URL||"https://zhwnhauqghartdrtpzjz.supabase.co", key=env.SUPABASE_ANON_KEY||"sb_publishable_WMkDYj3bmS9JkKofyYllvw_bnTBaO1C";
 const u=new URL(base+"/rest/v1/blog_posts");u.searchParams.set("select","slug,published_at");u.searchParams.set("status","eq.published");u.searchParams.set("order","published_at.desc");u.searchParams.set("limit","5000");
 const r=await fetch(u,{headers:{apikey:key,Authorization:"Bearer "+key}});
 if(!r.ok)return new Response("Sitemap unavailable",{status:502});
 const rows=await r.json();const urls=[{loc:"https://temanles.pages.dev/",freq:"weekly",priority:"1.0"},{loc:"https://temanles.pages.dev/blog/",freq:"daily",priority:"0.8"},...rows.map(p=>({loc:"https://temanles.pages.dev/blog/"+encodeURIComponent(p.slug),last:p.published_at,freq:"monthly",priority:"0.7"}))];
 const xml='<?xml version="1.0" encoding="UTF-8"?><urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">'+urls.map(x=>'<url><loc>'+x.loc+'</loc>'+(x.last?'<lastmod>'+new Date(x.last).toISOString()+'</lastmod>':"")+'<changefreq>'+x.freq+'</changefreq><priority>'+x.priority+'</priority></url>').join("")+'</urlset>';
 return new Response(xml,{headers:{"content-type":"application/xml;charset=UTF-8","cache-control":"public, max-age=300"}});
}