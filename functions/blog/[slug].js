export async function onRequestGet({request, env}) {
  const url = new URL(request.url);
  const slug = url.pathname.replace(/^\/blog\//, "").replace(/\/$/, "");
  if (!slug || slug.includes("/")) return new Response("Not found", {status:404});
  const endpoint = env.SUPABASE_URL || "https://zhwnhauqghartdrtpzjz.supabase.co";
  const key = env.SUPABASE_ANON_KEY || "sb_publishable_WMkDYj3bmS9JkKofyYllvw_bnTBaO1C";
  const query = new URL(endpoint + "/rest/v1/blog_posts");
  query.searchParams.set("select","title,slug,excerpt,content_markdown,category,tags,cover_image_url,cover_image_alt,author_name,published_at,meta_title,meta_description,focus_keyword");
  query.searchParams.set("slug","eq."+slug); query.searchParams.set("status","eq.published"); query.searchParams.set("limit","1");
  const res = await fetch(query, {headers:{apikey:key,Authorization:"Bearer "+key}});
  if (!res.ok) return new Response("Blog temporarily unavailable", {status:502});
  const rows = await res.json(); const p = rows[0];
  if (!p) return new Response("<!doctype html><html lang=\"id\"><meta charset=\"utf-8\"><title>Artikel tidak ditemukan — TemanLes</title><h1>Artikel tidak ditemukan</h1><a href=\"/blog/\">Kembali ke blog</a></html>", {status:404,headers:{"content-type":"text/html;charset=UTF-8"}});
  const esc = s => String(s ?? "").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
  const md = s => {
    const lines=String(s||"").split(/\r?\n/); let out="", list=false;
    for(const line of lines){const t=line.trim(); if(!t){if(list){out+="</ul>";list=false;}continue;}
      if(/^[-*] /.test(t)){if(!list){out+="<ul>";list=true;}out+="<li>"+inline(t.slice(2))+"</li>";continue;}
      if(list){out+="</ul>";list=false;}
      const h=t.match(/^(#{1,3})\s+(.+)$/); if(h){out+="<h"+h[1].length+">"+inline(h[2])+"</h"+h[1].length+">";continue;}
      if(/^> /.test(t)){out+="<blockquote>"+inline(t.slice(2))+"</blockquote>";continue;}
      out+="<p>"+inline(t)+"</p>";
    } if(list)out+="</ul>"; return out;
  };
  const inline = s => esc(s).replace(/\*\*(.+?)\*\*/g,"<strong>$1</strong>").replace(/\*(.+?)\*/g,"<em>$1</em>").replace(/\[(.+?)\]\((https:\/\/[^\s)]+)\)/g,'<a href="$2" rel="noopener">$1</a>');
  const title=esc(p.meta_title||p.title), desc=esc(p.meta_description||p.excerpt), canonical="https://temanles.com/blog/"+encodeURIComponent(p.slug);
  const image=p.cover_image_url?'<meta property="og:image" content="'+esc(p.cover_image_url)+'"><meta name="twitter:image" content="'+esc(p.cover_image_url)+'">':"";
  const date=p.published_at?new Date(p.published_at).toISOString():new Date().toISOString();
  const articleSchema={"@context":"https://schema.org","@type":"Article","headline":p.title,"description":p.meta_description||p.excerpt,"image":p.cover_image_url?[p.cover_image_url]:undefined,"datePublished":date,"dateModified":date,"author":{"@type":"Organization","name":p.author_name||"Tim TemanLes"},"publisher":{"@type":"Organization","name":"TemanLes","url":"https://temanles.com"},"mainEntityOfPage":canonical};
  const html='<!doctype html><html lang="id"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>'+title+'</title><meta name="description" content="'+desc+'"><meta name="robots" content="index,follow,max-image-preview:large"><link rel="canonical" href="'+canonical+'"><meta property="og:type" content="article"><meta property="og:site_name" content="TemanLes"><meta property="og:title" content="'+title+'"><meta property="og:description" content="'+desc+'"><meta property="og:url" content="'+canonical+'">'+image+'<meta name="twitter:card" content="summary_large_image"><script type="application/ld+json">'+JSON.stringify(articleSchema).replace(/</g,"\\u003c")+'</script><link rel="preconnect" href="https://fonts.googleapis.com"><link href="https://fonts.googleapis.com/css2?family=DM+Sans:wght@400;500;700;800&family=Plus+Jakarta+Sans:wght@600;700;800&display=swap" rel="stylesheet"><style>*{box-sizing:border-box}body{margin:0;background:#fffaf4;color:#202b45;font:17px/1.85 "DM Sans",sans-serif}.wrap{width:min(820px,calc(100% - 36px));margin:auto}.nav{padding:20px 0;display:flex;justify-content:space-between;align-items:center}.nav a{color:#315cff;text-decoration:none;font-weight:800}.article{background:white;border:1px solid #f0edf5;border-radius:28px;padding:clamp(22px,5vw,54px);margin:26px auto 60px;box-shadow:0 20px 60px #29366c0c}.crumb{font-size:13px;color:#7c8499}.crumb a{color:#315cff;text-decoration:none}.category{display:inline-block;background:#fff0e5;color:#ed744c;border-radius:99px;padding:7px 13px;font-size:12px;font-weight:800;margin:25px 0 8px}.article h1{font:800 clamp(32px,6vw,50px)/1.15 "Plus Jakarta Sans";letter-spacing:-1.7px;color:#172554;margin:12px 0}.meta{font-size:13px;color:#77819a}.cover{width:100%;aspect-ratio:16/9;object-fit:cover;border-radius:20px;margin:26px 0}.content h2,.content h3{font:800 25px/1.3 "Plus Jakarta Sans";color:#172554;margin:32px 0 10px}.content h3{font-size:21px}.content p{margin:0 0 18px}.content ul{padding-left:24px}.content li{margin:7px 0}.content a{color:#315cff}.content blockquote{border-left:4px solid #ff9a69;padding:10px 20px;background:#fff4ec;border-radius:0 12px 12px 0}.back{display:inline-flex;margin-top:28px;color:#315cff;text-decoration:none;font-weight:800}@media(max-width:600px){.article{border-radius:20px;margin-top:10px}}</style></head><body><div class="wrap"><nav class="nav"><a href="/">TemanLes</a><a href="/blog/">← Semua artikel</a></nav><main class="article"><div class="crumb"><a href="/">Beranda</a> / <a href="/blog/">Blog</a> / '+esc(p.category)+'</div><span class="category">'+esc(p.category)+'</span><h1>'+esc(p.title)+'</h1><div class="meta">Oleh '+esc(p.author_name||"Tim TemanLes")+' · '+new Date(date).toLocaleDateString("id-ID",{day:"numeric",month:"long",year:"numeric"})+'</div>'+(p.cover_image_url?'<img class="cover" src="'+esc(p.cover_image_url)+'" alt="'+esc(p.cover_image_alt||p.title)+'" loading="eager">':"")+'<div class="content">'+md(p.content_markdown)+'</div><a class="back" href="/blog/">← Baca artikel lainnya</a></main></div></body></html>';
  // Force every legacy Pages-domain URL in article content onto the production domain.
  // This protects old posts and future posts even if an editor pastes a Pages URL.
  const finalHtml = html.replace(/(?:https?:)?\\/\\/(?:www\\.)?temanles\\.pages\\.dev/gi, "https://temanles.com")
    .replace(/\\btemanles\\.pages\\.dev\\b/gi, "temanles.com");
  return new Response(finalHtml,{headers:{"content-type":"text/html;charset=UTF-8","cache-control":"public, max-age=300, s-maxage=900"}});
}