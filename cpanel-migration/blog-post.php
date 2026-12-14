<?php
declare(strict_types=1);
require_once __DIR__ . '/temanles-config.php';
function tl_escape($v): string { return htmlspecialchars((string)($v ?? ''), ENT_QUOTES | ENT_SUBSTITUTE, 'UTF-8'); }
function tl_supabase_get(string $table, array $params): array {
  $url = rtrim(TL_SUPABASE_URL, '/') . '/rest/v1/' . rawurlencode($table) . '?' . http_build_query($params, '', '&', PHP_QUERY_RFC3986);
  $ch = curl_init($url);
  curl_setopt_array($ch, [CURLOPT_RETURNTRANSFER=>true, CURLOPT_TIMEOUT=>20, CURLOPT_HTTPHEADER=>['apikey: '.TL_SUPABASE_ANON_KEY,'Authorization: Bearer '.TL_SUPABASE_ANON_KEY,'Accept: application/json']]);
  $body = curl_exec($ch); $code = (int)curl_getinfo($ch, CURLINFO_HTTP_CODE); $err = curl_error($ch); curl_close($ch);
  if ($body === false || $code < 200 || $code >= 300) { error_log('TemanLes Supabase read failed: HTTP '.$code.' '.$err); throw new RuntimeException('Konten sementara tidak tersedia.'); }
  $data = json_decode($body, true); return is_array($data) ? $data : [];
}
function tl_inline_md(string $s): string {
  $s = tl_escape($s);
  $s = preg_replace('/\*\*(.+?)\*\*/s', '<strong>$1</strong>', $s);
  $s = preg_replace('/(?<!\*)\*([^*]+)\*(?!\*)/s', '<em>$1</em>', $s);
  $s = preg_replace_callback('/\[([^\]]+)\]\((https:\/\/[^\s)]+)\)/', function($m) {
    $href = html_entity_decode($m[2], ENT_QUOTES, 'UTF-8');
    if (parse_url($href, PHP_URL_SCHEME) !== 'https') return $m[1];
    return '<a href="'.tl_escape($href).'" rel="noopener noreferrer">'.$m[1].'</a>';
  }, $s);
  return $s;
}
function tl_markdown(string $md): string {
  $out=[]; $list=false;
  foreach (preg_split('/\r?\n/', $md) as $line) {
    $t=trim($line);
    if ($t==='') { if($list){$out[]='</ul>';$list=false;} continue; }
    if (preg_match('/^[-*] (.+)$/',$t,$m)) { if(!$list){$out[]='<ul>';$list=true;} $out[]='<li>'.tl_inline_md($m[1]).'</li>'; continue; }
    if($list){$out[]='</ul>';$list=false;}
    if(preg_match('/^(#{1,3})\s+(.+)$/',$t,$m)){ $n=strlen($m[1]); $out[]="<h$n>".tl_inline_md($m[2])."</h$n>"; continue; }
    if(preg_match('/^>\s+(.+)$/',$t,$m)){ $out[]='<blockquote>'.tl_inline_md($m[1]).'</blockquote>'; continue; }
    $out[]='<p>'.tl_inline_md($t).'</p>';
  }
  if($list)$out[]='</ul>'; return implode("\n",$out);
}

$slug = trim((string)($_GET['slug'] ?? ''));
if ($slug === '' || !preg_match('/^[a-z0-9-]+$/', $slug)) { http_response_code(404); exit('Artikel tidak ditemukan'); }
try {
  $rows = tl_supabase_get('blog_posts', ['select'=>'title,slug,excerpt,content_markdown,category,tags,cover_image_url,cover_image_alt,author_name,published_at,meta_title,meta_description,focus_keyword','slug'=>'eq.'.$slug,'status'=>'eq.published','limit'=>'1']);
} catch(Throwable $e) { http_response_code(503); exit('Blog sedang tidak tersedia. Silakan coba lagi.'); }
$p = $rows[0] ?? null;
if (!$p) { http_response_code(404); $title='Artikel tidak ditemukan'; $desc='Artikel yang kamu cari tidak tersedia.'; $canonical=TL_SITE_URL.'/blog/'; $content='<h1>Artikel tidak ditemukan</h1><p><a href="/blog/">Kembali ke blog</a></p>'; }
else {
  $title=(string)($p['meta_title'] ?: $p['title']); $desc=(string)($p['meta_description'] ?: $p['excerpt']); $canonical=TL_SITE_URL.'/blog/'.rawurlencode($p['slug']);
  $content=tl_markdown((string)$p['content_markdown']);
}
$schema=['@context'=>'https://schema.org','@type'=>'Article','headline'=>$p['title']??$title,'description'=>$p['meta_description']??$desc,'datePublished'=>$p['published_at']??null,'author'=>['@type'=>'Organization','name'=>$p['author_name']??'Tim TemanLes'],'publisher'=>['@type'=>'Organization','name'=>'TemanLes','url'=>TL_SITE_URL],'mainEntityOfPage'=>$canonical];
if (!empty($p['cover_image_url'])) $schema['image']=[$p['cover_image_url']];
?><!doctype html><html lang="id"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title><?=tl_escape($title)?></title><meta name="description" content="<?=tl_escape($desc)?>"><meta name="robots" content="index,follow,max-image-preview:large"><link rel="canonical" href="<?=tl_escape($canonical)?>"><meta property="og:type" content="article"><meta property="og:site_name" content="TemanLes"><meta property="og:title" content="<?=tl_escape($title)?>"><meta property="og:description" content="<?=tl_escape($desc)?>"><meta property="og:url" content="<?=tl_escape($canonical)?>"><?php if(!empty($p['cover_image_url'])):?><meta property="og:image" content="<?=tl_escape($p['cover_image_url'])?>"><meta name="twitter:image" content="<?=tl_escape($p['cover_image_url'])?>"><?php endif;?><meta name="twitter:card" content="summary_large_image"><script type="application/ld+json"><?=json_encode($schema,JSON_UNESCAPED_SLASHES|JSON_UNESCAPED_UNICODE|JSON_HEX_TAG)?></script><link rel="preconnect" href="https://fonts.googleapis.com"><link href="https://fonts.googleapis.com/css2?family=DM+Sans:wght@400;500;700;800&family=Plus+Jakarta+Sans:wght@600;700;800&display=swap" rel="stylesheet"><style>*{box-sizing:border-box}body{margin:0;background:#fffaf4;color:#202b45;font:17px/1.85 "DM Sans",sans-serif}.wrap{width:min(820px,calc(100% - 36px));margin:auto}.nav{padding:20px 0;display:flex;justify-content:space-between;align-items:center}.nav a{color:#315cff;text-decoration:none;font-weight:800}.article{background:white;border:1px solid #f0edf5;border-radius:28px;padding:clamp(22px,5vw,54px);margin:26px auto 60px;box-shadow:0 20px 60px #29366c0c}.crumb{font-size:13px;color:#7c8499}.crumb a{color:#315cff;text-decoration:none}.category{display:inline-block;background:#fff0e5;color:#ed744c;border-radius:99px;padding:7px 13px;font-size:12px;font-weight:800;margin:25px 0 8px}.article h1{font:800 clamp(32px,6vw,50px)/1.15 "Plus Jakarta Sans";letter-spacing:-1.7px;color:#172554;margin:12px 0}.meta{font-size:13px;color:#77819a}.cover{width:100%;aspect-ratio:16/9;object-fit:cover;border-radius:20px;margin:26px 0}.content h2,.content h3{font:800 25px/1.3 "Plus Jakarta Sans";color:#172554;margin:32px 0 10px}.content h3{font-size:21px}.content p{margin:0 0 18px}.content ul{padding-left:24px}.content li{margin:7px 0}.content a{color:#315cff}.content blockquote{border-left:4px solid #ff9a69;padding:10px 20px;background:#fff4ec;border-radius:0 12px 12px 0}.back{display:inline-flex;margin-top:28px;color:#315cff;text-decoration:none;font-weight:800}@media(max-width:600px){.article{border-radius:20px;margin-top:10px}}</style></head><body><div class="wrap"><nav class="nav"><a href="/">TemanLes</a><a href="/blog/">← Semua artikel</a></nav><main class="article"><div class="crumb"><a href="/">Beranda</a> / <a href="/blog/">Blog</a></div><?php if($p):?><span class="category"><?=tl_escape($p['category']??'Pendidikan')?></span><h1><?=tl_escape($p['title'])?></h1><div class="meta">Oleh <?=tl_escape($p['author_name']??'Tim TemanLes')?> · <?=!empty($p['published_at'])?date('d F Y',strtotime($p['published_at'])):''?></div><?php if(!empty($p['cover_image_url'])):?><img class="cover" src="<?=tl_escape($p['cover_image_url'])?>" alt="<?=tl_escape($p['cover_image_alt']??$p['title'])?>" loading="eager"><?php endif;?><?php endif;?><div class="content"><?=$content?></div><a class="back" href="/blog/">← Baca artikel lainnya</a></main></div></body></html>