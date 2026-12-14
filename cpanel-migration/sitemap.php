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

header('Content-Type: application/xml; charset=UTF-8');
$urls=[['loc'=>TL_SITE_URL.'/','freq'=>'weekly','priority'=>'1.0'],['loc'=>TL_SITE_URL.'/blog/','freq'=>'daily','priority'=>'0.8']];
$landingPages=['les-privat-sd','les-privat-smp','les-privat-sma','les-matematika','les-bahasa-inggris','les-fisika','les-kimia','les-biologi','les-bahasa-indonesia','les-mengaji','les-musik','les-coding','les-calistung','daftar-guru'];
foreach($landingPages as $path){$urls[]=['loc'=>TL_SITE_URL.'/'.$path.'/','freq'=>'monthly','priority'=>($path==='daftar-guru'?'0.6':'0.8')];}
try { $rows=tl_supabase_get('blog_posts',['select'=>'slug,published_at','status'=>'eq.published','order'=>'published_at.desc','limit'=>'5000']); foreach($rows as $p){$urls[]=['loc'=>TL_SITE_URL.'/blog/'.rawurlencode($p['slug']),'last'=>$p['published_at']??null,'freq'=>'monthly','priority'=>'0.7'];} } catch(Throwable $e) { error_log('TemanLes sitemap: '.$e->getMessage()); }
echo '<?xml version="1.0" encoding="UTF-8"?>'."\n".'<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">';
foreach($urls as $u){echo '<url><loc>'.htmlspecialchars($u['loc'],ENT_XML1|ENT_QUOTES,'UTF-8').'</loc>';if(!empty($u['last']))echo '<lastmod>'.date(DATE_W3C,strtotime($u['last'])).'</lastmod>';echo '<changefreq>'.$u['freq'].'</changefreq><priority>'.$u['priority'].'</priority></url>';}
echo '</urlset>';
