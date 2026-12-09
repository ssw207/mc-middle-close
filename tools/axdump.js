ObjC.import('ApplicationServices');
ObjC.import('AppKit');
function attr(el, name) {
  var r = Ref();
  var err = $.AXUIElementCopyAttributeValue(el, $(name), r);
  if (err !== 0) return {err: err};
  return {v: r[0]};
}
function str(el, name) {
  var a = attr(el, name);
  if (a.err !== undefined) return '';
  try { var o = ObjC.castRefToObject(a.v); return ObjC.unwrap(o.description); } catch (e) { return '?'; }
}
function names(el) {
  var r = Ref();
  if ($.AXUIElementCopyAttributeNames(el, r) !== 0) return '';
  try { return ObjC.unwrap(ObjC.castRefToObject(r[0]).componentsJoinedByString(',')); } catch (e) { return '?'; }
}
function actions(el) {
  var r = Ref();
  if ($.AXUIElementCopyActionNames(el, r) !== 0) return '';
  try { return ObjC.unwrap(ObjC.castRefToObject(r[0]).componentsJoinedByString(',')); } catch (e) { return '?'; }
}
var out = [];
function walk(el, depth, max) {
  var role = str(el, 'AXRole'), id = str(el, 'AXIdentifier'), sub = str(el, 'AXSubrole');
  var title = str(el, 'AXTitle'); if (title.length > 0) title = '<len ' + title.length + '>';
  out.push('  '.repeat(depth) + role + ' sub=' + sub + ' id=' + id + ' title=' + title +
    ' pos=' + str(el, 'AXPosition').replace(/\s+/g, ' ') + ' size=' + str(el, 'AXSize').replace(/\s+/g, ' ') +
    ' actions=[' + actions(el) + ']' + (depth >= 2 ? ' attrs=[' + names(el) + ']' : ''));
  if (depth >= max) return;
  var c = attr(el, 'AXChildren');
  if (c.err !== undefined) { return; }
  var arr = ObjC.castRefToObject(c.v);
  var n = arr.count;
  for (var i = 0; i < n && i < 40; i++) walk(arr.objectAtIndex(i), depth + 1, max);
}
function run(argv) {
  var maxDepth = parseInt(argv[1] || '4');
  argv[0].split(',').forEach(function (bid) {
    var apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier($(bid));
    out.push('== ' + bid + ' count=' + apps.count);
    for (var i = 0; i < apps.count; i++) {
      var pid = apps.objectAtIndex(i).processIdentifier;
      var app = $.AXUIElementCreateApplication(pid);
      walk(app, 0, maxDepth);
    }
  });
  return out.join('\n');
}
