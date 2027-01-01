import haxe.ds.EnumValueMap;
import haxe.ds.Option;
import hscript.Macro;
import hscript.Tools;
import hscript.Async;
import hscript.Printer;
import hscript.Checker;
import hscript.Parser;
import hscript.Interp;
import haxe.unit.*;
import haxe.Json;

// TODO: tests regex
class TestHScript extends TestCase {
	/**
	 * @param x Code to run
	 * @param v Expected return value
	 * @param vars Variables to use
	 * @param allowTypes Allow types parsing on script (default: false)
	 * @param pos `trace()` call information
	 */
	function assertScript(x:String, v:Dynamic, ?vars:Dynamic, allowTypes = false, allowRegex = false, ?excluded:Array<String>, ?pos:haxe.PosInfos) {
		var p = new hscript.Parser();
		p.allowTypes = allowTypes;
		p.allowRegex = allowRegex;
		p.allowMetadata = true;
		var program = p.parseString(x);
		var bytes = hscript.Bytes.encode(program, allowTypes);
		program = hscript.Bytes.decode(bytes, allowTypes);
		var interp = new hscript.Interp();
		interp.warnHandler = disableWarn; // don't print any warning
		// #if js
		// if( optimize ) interp = new hscript.JsInterp();
		// #end
		if( vars != null )
			for( v in Reflect.fields(vars) )
				interp.variables.set(v,Reflect.field(vars,v));
		if( excluded != null )
			interp.localImportBlacklist = excluded;
		var ret : Dynamic = interp.execute(program);
		interp.dispose();
		if(Reflect.isEnumValue(v) && Reflect.isEnumValue(ret)) {
			if(!Type.enumEq(v, ret)) {
				assertEquals(Std.string(v), Std.string(ret), pos);
			} else {
				assertTrue(true, pos);
			}
		} else assertEquals(v, ret, pos);
	}

	/**
	 * @param code Code to run
	 * @param vars Variables to use
	 * @param allowTypes Allow types parsing on script (default: true)
	 * @param pos `trace()` call information
	 */
	function assertScriptRun(code:String, ?vars:Dynamic, allowTypes:Bool = true, allowRegex = false, ?excluded:Array<String> , ?pos:haxe.PosInfos) {
		var p = new hscript.Parser();
		p.allowTypes = allowTypes;
		p.allowMetadata = true;
		var program = p.parseString(code);
		var bytes = hscript.Bytes.encode(program, allowTypes);
		program = hscript.Bytes.decode(bytes, allowTypes);
		var interp = new hscript.Interp();
		interp.warnHandler = disableWarn; // don't print any warning
		// #if js
		// if( optimize ) interp = new hscript.JsInterp();
		// #end
		if (vars != null)
			for (v in Reflect.fields(vars))
				interp.variables.set(v, Reflect.field(vars, v));
		if (excluded != null)
			interp.localImportBlacklist = excluded;
		var success:Bool = false;
		try {
			interp.execute(program);
			success = true;
		}
		catch(e:hscript.Expr.Error) {
			trace('Error: ${Printer.errorToString(e)}');
		}
		interp.dispose();
		assertTrue(success, pos);
	}

	@:noCompletion static function disableWarn(_:hscript.Expr.Error):Void {}

	function test():Void {
		assertScript("0",0);
		assertScript("var o = { x : 1 }; o.x = 5; o.x", 5);
		assertScript("var o = { x : 1 }; o.x += 2; o.x *= 3; o.x", 9);
		assertScript("var a = 0; var b = 0; if( a == 0 ) a = 1 else b = 2; a + b", 1);
		assertScript("var a = 3; if( a > 2 ) return 5; 3", 5);
		assertScript("for( i in 0...10 ) if( i == 4 ) return i; -1", 4);
		assertScript("var o = { a : 2, b : 3 }; o.a + o.b", 5);
		assertScript("var o = { n : 1 }; var a = o.n++; o.n-- + a + o.n", 4);
		assertScript("0xFF", 255);
		#if !(php || python)
			#if haxe3
			assertScript("0xBFFFFFFF", 0xBFFFFFFF);
			assertScript("0x7FFFFFFF", 0x7FFFFFFF);
			#elseif !neko
			assertScript("n(0xBFFFFFFF)", 0xBFFFFFFF, { n : haxe.Int32.toNativeInt });
			assertScript("n(0x7FFFFFFF)", 0x7FFFFFFF, { n : haxe.Int32.toNativeInt } );
			#end
		#end
		assertScript("-123",-123);
		assertScript("- 123",-123);
		assertScript("1.546",1.546);
		assertScript(".545",.545);
		assertScript("1e5",100000);
		assertScript("1.2e2",120);
		assertScript("100e-2",1);
		assertScript("1.2e-1",0.12);
		assertScript("'bla'","bla");
		assertScript("null",null);
		assertScript("true",true);
		assertScript("false",false);
		assertScript("1 == 2",false);
		assertScript("1.3 == 1.3",true);
		assertScript("5 > 3",true);
		assertScript("0 < 0",false);
		assertScript("-1 <= -1",true);
		assertScript("1 + 2",3);
		assertScript("~545",-546);
		assertScript("'abc' + 55","abc55");
		assertScript("'abc' + 'de'","abcde");
		assertScript("-1 + 2",1);
		assertScript("1 / 5",0.2);
		assertScript("3 * 2 + 5",11);
		assertScript("3 * (2 + 5)",21);
		assertScript("3 * 2 // + 5 \n + 6",12);
		assertScript("3 /* 2\n */ + 5",8);
		assertScript("[55,66,77][1]",66);
		assertScript("[11,22,33,][2]", 33);
		assertScript("var a = [55]; a[0] *= 2; a[0]",110);
		assertScript("x",55,{ x : 55 });
		assertScript("var y = 33; y",33);
		assertScript("{ 1; 2; 3; }",3);
		//assertScript("{ var x = 0; } x",55,{ x : 55 }); // this fails because of how locals are handled
		assertScript("o.val",55,{ o : { val : 55 } });
		assertScript("o.val",null,{ o : {} });
		assertScript("var a = 1; a++",1);
		assertScript("var a = 1; a++; a",2);
		assertScript("var a = 1; ++a",2);
		assertScript("var a = 1; a *= 3",3);
		assertScript("a = b = 3; a + b",6);
		assertScript("add(1,2)",3,{ add : function(x,y) return x + y });
		assertScript("a.push(5); a.pop() + a.pop()",8,{ a : [3] });
		assertScript("if( true ) 1 else 2",1);
		assertScript("if( false ) 1 else 2",2);
		assertScript("var t = 0; for( x in [1,2,3] ) t += x; t",6);
		assertScript("var a = new Array(); for( x in 0...5 ) a[x] = x; a.join('-')","0-1-2-3-4");
		assertScript("(function(a,b) return a + b)(4,5)",9);
		//assertScript("var y = 0; var add = function(a) y += a; add(5); add(3); y", 8);
		assertScript("var a = [1,[2,[3,[4,null]]]]; var t = 0; while( a != null ) { t += a[0]; a = a[1]; }; t",10);
		assertScript("var a = false; do { a = true; } while (!a); a;",true);
		assertScript("var t = 0; for( x in 1...10 ) t += x; t", 45);
		assertScript("var t = 0; for( x in new IntIterator(1,10) ) t +=x; t", 45);
		assertScript("var x = 1; try { var x = 66; throw 789; } catch( e : Dynamic ) e + x",790);
		assertScript("var x = 1; try { var x = 66; throw 789; } catch( e ) e + x",790); // without explicit type
		assertScript("var x = 1; var f = function(x) throw x; try f(55) catch( e : Dynamic ) e + x",56);
		assertScript("var i=2; if( true ) --i; i",1);
		assertScript("var i=0; if( i++ > 0 ) i=3; i",1);
		assertScript("var a = 5/2; a",2.5);
		assertScript("{ x = 3; x; }", 3);
		assertScript("{ x : 3, y : {} }.x", 3);
		assertScript("function bug() return { \n }\nbug().x", null);
		assertScript("1 + 2 == 3", true);
		assertScript("-2 == 3 - 5", true);
		assertScript("var x=-3; x", -3);
		assertScript("var a:Array<Dynamic>=[1,2,4]; a[2]", 4, null, true);
		assertScript("/**/0", 0);
		assertScript("x=1;x*=-2", -2);
		assertScript("var f = x -> x + 1; f(3)", 4);
		assertScript("var f = () -> 55; f()", 55);
		assertScript("var f = (x) -> x + 1; f(3)", 4);
		assertScript("var f = (x:Int) -> x + 1; f(3)", 4);
		assertScript("var f = (x,y) -> x + y; f(3,1)", 4);
		assertScript("var f = (x,y:Int) -> x + y; f(3,1)", 4);
		assertScript("var f = (x:Int,y:Int) -> x + y; f(3,1)", 4);
		assertScript("var f:Int->Int->Int = (x:Int,y:Int) -> x + y; f(3,1)", 4, null, true);
		assertScript("var f:(x:Int, y:Int)->Int = (x:Int,y:Int) -> x + y; f(3,1)", 4, null, true);
		// skipping those until issues with locals are addressed
		//assertScript("var f:(x:Int)->(y:Int, z:Int)->Int = (x:Int) -> (y:Int, z:Int) -> x + y + z; f(3)(1, 2)", 6, null, true);
		//assertScript("var f:(x:Int)->(Int, Int)->Int = (x:Int) -> (y:Int, z:Int) -> x + y + z; f(3)(1, 2)", 6, null, true);
		assertScript("var a = 10; var b = 5; a - -b", 15);
		assertScript("var a = 10; var b = 5; a - b / 2", 7.5);
		assertScript("var a; a", null);
		assertScript("var a = 1, b = 5; a + b;", 6);
		assertScript("var a, b = 5; if (a == null) a = 2; a + b;", 7);
		assertScript("var a:Int; a", null, null, true);
		assertScript("var a:Int = 1, b:Int = 5; a + b;", 6, null, true);
		assertScript("var a:Int, b:Int = 5; if (a == null) a = 2; a + b;", 7, null, true);
		assertScript("false && xxx", false);
		assertScript("true || xxx", true);
		assertScript("[for( x in arr ) switch( x ) { case 1: 55; case 3: 66; default: 0; }].join(':')",'55:0:66',{ arr : [1,2,3] });
		assertScript("switch( x ) { case 1: 55; case 3: 66; default: 0; }",66 ,{ x : 3 });
		assertScript("var a = 1; switch( b ) { default: a = 2; }; a", 2, { b : 2 });
		assertScript("var a = 1; switch( b ) { case 2: a = 100; default: a = 2; }; a", 100, { b : 2 });
		assertScript("var a = 3; switch( b ) { case 2: if (a == 1) { a = 100; } else { a = 99; }; default: a = 2; }; a", 99, { b : 2 });
		assertScript("var f = (x) -> 0x00; f(f = (x) -> 0x01)", 0x00);
		assertScript("var counter = 0; function meow() { counter++; } meow(); counter", 1);
	}

	function testNullFieldAccess():Void {
		var pt = {
			x : 10,
			call : function() { return 11; }
		};
		var vars = {
			ptnull : null,
			pt: pt,
			pt2null : {pt : null},
			pt2: {pt : pt}
		}
		assertScript("ptnull?.x", null, vars);
		//assertScript("ptnull?.pt.x", null, vars); // TODO: fix this later
		assertScript("ptnull?.call()", null, vars);
		//assertScript("ptnull?.pt.call()", null, vars);
		assertScript("pt?.x", 10, vars);
		assertScript("pt?.call()", 11, vars);
		assertScript("pt2null?.pt", null, vars);
		assertScript("pt2null?.pt?.x", null, vars);
		assertScript("pt2null?.pt?.call()", null, vars);
		assertScript("pt2?.pt", pt, vars);
		assertScript("pt2?.pt?.x", 10, vars);
		assertScript("pt2?.pt?.call()", 11, vars);
		assertScript("ptnull ?? 12", 12, vars);
		assertScript("pt2null.pt ?? 12", 12, vars);
		assertScript("ptnull?.x ?? 12", 12, vars);
		assertScript("pt?.x ?? 12", 10, vars);
		assertScript("pt.y ?? 12", 12, vars);
		// we forgot about trigraphs guys ("??=" becomes "#")

		// It only happens on linux systems (not sure if happens on macOS as well). 
		// Fortunately it doesn't affect runtime texts (via `sys.io.File.getContent()`) and 
		// concatenated strings (workaround made for parsing the operator correctly)

		// thanks for looking in the code cne fans!! :3 - Jamextreme140
		#if (linux || mac)
		assertScript("var i = 10; var counter = 0; function meow() { counter += 1; return 10; } i ??" + "= meow(); counter", 0);
		#else
		assertScript("var i = 10; var counter = 0; function meow() { counter += 1; return 10; } i ?" + "?= meow(); counter", 0);
		#end
	}

	function testIsOperator():Void {
		assertScript("10 is Int", true);
		assertScript("10.0 is Int", true);
		assertScript("10.1 is Int", false);
		assertScript("10 is Float", true);
		assertScript("10.0 is Float", true);
		assertScript("10.1 is Float", true);
		assertScript("10 is String", false);
		assertScript('"hscript" is String', true);
		assertScript('"" is String', true);
		assertScript('true is Bool', true);
		assertScript('false is Bool', true);
		assertScript('0 is Bool', false);
		assertScript('1 is Bool', false);
		assertScript('1 is Bool', false);
		assertScript("10 is Dynamic", true);
		assertScript("10.1 is Dynamic", true);
		assertScript('"hscript" is Dynamic', true);
		assertScript('null is Int', false);
		assertScript('null is Float', false);
		assertScript('null is String', false);
		assertScript('null is Bool', false);
		assertScript('null is Dynamic', false);
	}

	function testMap():Void {
		var objKey = { ok:true };
		var vars = {
			stringMap: ["foo" => "Foo", "bar" => "Bar"],
			intMap:[100 => "one hundred"],
			objKey: objKey,
			objMap:[objKey => "ok"],
			enumKey:Option.Some("some"),
			enumMap:new EnumValueMap<Option<String>, String>(),
			stringIntMap: ["foo" => 100]
		}
		vars.enumMap.set(vars.enumKey, "ok");

		assertScript('stringMap["foo"]', "Foo", vars);
		assertScript('intMap[100]', "one hundred", vars);
		assertScript('objMap[objKey]', "ok", vars);
		assertScript('enumMap[enumKey]', "ok", vars);
		assertScript('stringMap["a"] = "A"; stringMap["a"]', "A", vars);
		assertScript('intMap[200] = objMap[{foo:false}] = enumMap[enumKey] = "A"', "A", vars);
		assertEquals('A', vars.intMap[200]);
		assertEquals('A', vars.enumMap.get(vars.enumKey));
		for (key in vars.objMap.keys()) {
			if (key != objKey) {
				assertEquals(false, (key:Dynamic).foo);
				assertEquals('A', vars.objMap[key]);
			}
		}
		assertScript('
			var keys = [];
			for (key in stringMap.keys()) keys.push(key);
			keys.join("_");
		', {
			var keys = [];
			for (key in vars.stringMap.keys()) keys.push(key);
			keys.join("_");
		}, vars);
		assertScript('stringMap.remove("foo"); stringMap.exists("foo");', false, vars);
		assertScript('stringMap["foo"] = "a"; stringMap["foo"] += "b"', 'ab', vars);
		assertEquals('ab', vars.stringMap['foo']);
		assertScript('stringIntMap["foo"]++', 100, vars);
		assertEquals(101, vars.stringIntMap['foo']);
		assertScript('++stringIntMap["foo"]', 102, vars);
		assertScript('var newMap = ["foo"=>"foo"]; newMap["foo"];', 'foo', vars);
		#if (!php || (haxe_ver >= 3.3))
		assertScript('var newMap = [enumKey=>"foo"]; newMap[enumKey];', 'foo', vars);
		#end
		assertScript('var newMap = [{a:"a"}=>"foo", objKey=>"bar"]; newMap[objKey];', 'bar', vars);
	}

	function testPatternMatching():Void {
		// Literal match
		assertScript("switch(2) { case 1: 10; case 2: 20; }", 20);
		// Wildcard
		assertScript("switch('hello') { case _: 99; }", 99);
		// Variable binding
		assertScript("switch(42) { case x: x + 1; }", 43);
		// Array destructuring
		assertScript("switch([1,2,3]) { case [a,b,c]: a + b + c; }", 6);
		// Array with wildcard
		assertScript("switch([10,20,30]) { case [a,_,_]: a; }", 10);
		// Nested array pattern
		assertScript("switch([[1,2],[3,4]]) { case [[a,b],_]: a + b; }", 3);
		// Object pattern
		assertScript("switch({x:1,y:2}) { case {x:a,y:b}: a + b; }", 3);
		// Guard with binding
		assertScript("switch(10) { case x if x > 5: x * 2; }", 20);
		// Guard no match
		assertScript("switch(2) { case x if x > 5: 100; case _: 0; }", 0);
		// Guard match on second
		assertScript("switch(2) { case x if x > 5: 100; case x: x; }", 2);
		// Or pattern
		assertScript("switch(3) { case 1|3|5: true; case _: false; }", true);
		// Or pattern no match
		assertScript("switch(2) { case 1|3|5: true; case _: false; }", false);
		// String literal match
		assertScript("switch('foo') { case 'bar': 0; case 'foo': 1; case _: 2; }", 1);
		// First-match semantics
		assertScript("switch(1) { case 1: 10; case 1: 20; }", 10);
	}

	function testTypeParams():Void {
		// Type parameter with constraint (consumed at parse time, no runtime effect)
		assertScript("var f = function<T:Int>(x:T):T return x; f(5)", 5, null, true);
		assertScript("var f = function<T:Float>(x:T):T return x; f(1.5)", 1.5, null, true);
		// Multiple type params
		assertScript("var f = function<T,U>(x:T,y:U):T return x; f(1,'a')", 1, null, true);
	}

	function testAbstract():Void {
		// Basic abstract with constructor, verify __value__ is set
		assertScript("
			abstract MyInt(Int) {
				public function new(v) __value__ = v;
			}
			var x = new MyInt(42);
			x.__value__;
		", 42);
	}

	function testPatternAdvanced():Void {
		// Empty array match
		assertScript("switch([]) { case []: 1; case _: 0; }", 1);
		// Bool match
		assertScript("switch(false) { case false: 1; case true: 2; }", 1);
		// Null match
		assertScript("switch(null) { case null: 1; case _: 0; }", 1);
		// Float match
		assertScript("switch(1.5) { case 1.5: 1; case _: 0; }", 1);
		// Array in object pattern
		assertScript("switch({a:[1,2]}) { case {a:[x,y]}: x + y; }", 3);
		// Object in array pattern
		assertScript("switch([{x:1},{x:2}]) { case [{x:a},{x:b}]: a + b; }", 3);
		// Guard with or-pattern
		assertScript("switch(5) { case x if x > 10: 100; case 1|3|5: 1; case _: 0; }", 1);
		// Default case
		assertScript("switch(99) { case 1: 0; case _: 1; }", 1);
		// No default, no match
		assertScript("switch(99) { case 1: 10; }", null);
		// Multiple guards
		assertScript("switch(15) { case x if x > 0 && x < 10: 1; case x if x >= 10 && x < 20: 2; case _: 0; }", 2);
		// Variable binding preserved in body
		assertScript("switch('world') { case x: 'hello ' + x; }", "hello world");
		// Array with two elements only (not three)
		assertScript("switch([1,2,3]) { case [a,b]: a + b; case _: 0; }", 0);
		// Exact array length mismatch
		assertScript("switch([1]) { case [a,b]: 0; case [a]: a; }", 1);
	}

	function testAbstractAdvanced():Void {
		// Two different abstracts
		assertScript("
			abstract A(Int) {
				public function new(v) __value__ = v;
			}
			abstract B(String) {
				public function new(v) __value__ = v;
			}
			var a = new A(10);
			var b = new B('hi');
			a.__value__;
		", 10);
		// Two abstract instances
		assertScript("
			abstract Box(Int) {
				public function new(v) __value__ = v;
			}
			var a = new Box(3);
			var b = new Box(4);
			a.__value__ + b.__value__;
		", 7);
	}

	function testMetadataAdvanced():Void {
		// Metadata with string arg
		assertScript("@:deprecated('use newFunc') var x = 1; x", 1);
		// Metadata chained
		assertScript("@:a @:b @:c var x = 42; x", 42);
	}

	function testCrossFeature():Void {
		// Abstract with pattern matching (direct __value__ access)
		assertScript("
			abstract Box(Int) {
				public function new(v) __value__ = v;
			}
			var items = [new Box(1), new Box(2)];
			switch(items) {
				case [a,b]: a.__value__ + b.__value__;
				case _: 0;
			}
		", 3);
		// Type params with pattern matching
		assertScript("
			var pair = function<T,U>(a:T,b:U):Array<Dynamic> return [a,b];
			switch(pair(1,'two')) {
				case [x,y]: Std.string(x) + y;
			}
		", "1two", null, true);
	}

	function testAbstractMethods():Void {
		// Method with single param
		assertScript("
			abstract Calc(Int) {
				public function new(v) __value__ = v;
				public function triple(v) v * 3;
			}
			var c = new Calc(5);
			c.triple(4);
		", 12);
		// Method with multiple params
		assertScript("
			abstract Calc(Int) {
				public function new(v) __value__ = v;
				public function add(a,b) a + b;
			}
			var c = new Calc(0);
			c.add(10, 20);
		", 30);
		// Two instances calling methods
		assertScript("
			abstract Box(Int) {
				public function new(v) __value__ = v;
				public function mul(a) a * 2;
			}
			var a = new Box(1);
			var b = new Box(2);
			a.mul(5) + b.mul(10);
		", 30);
		// Method on different abstracts
		assertScript("
			abstract A(Int) {
				public function new(v) __value__ = v;
				public function ident(v) v;
			}
			abstract B(String) {
				public function new(v) __value__ = v;
				public function greet(v) 'hello ' + v;
			}
			var a = new A(99);
			var b = new B('world');
			a.ident(42) == 42 && b.greet('x') == 'hello x';
		", true);
	}

	function testMetadataUtilities():Void {
		// Metadata stored and retrievable via getMetas/getMeta
		var p = new Parser();
		var interp = new Interp();
		var ast = p.parseString("@:deprecated('v1') {x: 1}");
		var obj = interp.execute(ast);
		var metas = Interp.getMetas(obj);
		assertEquals(1, metas.length);
		assertEquals("deprecated", metas[0].name);
		assertEquals("v1", metas[0].params[0]);

		var params = Interp.getMeta(obj, "deprecated");
		assertEquals("v1", params[0]);

		assertEquals(null, Interp.getMeta(obj, "nonexistent"));
	}

	function testPackage():Void {
		assertScriptRun('package;');
		assertScriptRun('package my.pack;');
		assertScriptRun('package my.other.pack;');
	}

	function testImport() {
		assertScript('import haxe.ds.StringMap; StringMap', haxe.ds.StringMap);
		assertScript('import Math as HaxeMath; HaxeMath', Math);
		assertScript('using StringTools; "  hscript  ".trim()', "hscript");
		assertScript('using Lambda; [1, 2, 3, 4].find((i) -> return i == 2)', 2);
		// compiled class field imports
		assertScript('import StringTools.contains; contains("hscript", "hscript")', true);
		// scripted class field import
		assertScript('class M {public static function double(val:Float){return val * 2;}} import M.double; double(10)', 20, null, true);
		#if !hscriptNoWildcardImports
		// wildcard imports
		assertScript("import haxe.ds.*; StringMap", haxe.ds.StringMap);
		final script = "import haxe.ds.*; var a = new StringMap(); a.set('hiii', 0xF0); a.get('hiii')";
		assertScript(script, 0xF0);
		assertScript(script+"; StringTools.trim(' hello ')","hello");
		assertScript("import haxe.ds.*; Option.Some(123)", haxe.ds.Option.Some(123));
		#end
	}

	function testClass() {
		final classes = {"TestClass": TestClass};
		assertScript("class M {public var a:Int; function new(a:Int){this.a = a;}} var m = new M(10); m.a", 10, null, true);
		assertScript("class M {public static var N:Int = 10; public static function S(n:Int){return N += n;}} M.S(10)", 20, null, true);
		assertScript("class M {public var a:Int; function new(a:Int){this.a = a;}} class MA extends M {function new() {super(20);}} var ma = new MA(); ma.a", 20, null, true);
		assertScript("class M extends TestClass {function new() {super(16, 16);} override function getSum() {return super.getSum() * 2;}} var m = new M(); m.getSum()", 64, classes, true);
		assertScript("class T extends TestClass {function new() {super(32, 32);} override function getSum() {return getCustomSum(() -> {return 64;});} } var t = new T(); t.getSum()", 64, classes, true);
	}

	function testProperty() {
		assertScript("var hello(default, null):String = 'Hello world!'; hello", "Hello world!", null, true);
		assertScript("var n(default, set):Int = 16; function set_n(v):Int {return n = v;} n += 16; n", 32, null, true);
		assertScript("var p(get, set):Int; var _p:Int = 16; function get_p():Int {return _p;} function set_p(v):Int {return _p = v;} p += 16; p", 32, null, true);
		assertScript("@:isVar var m(get, set):String = 'hscript'; function get_m() return m; function set_m(v) return m = v; m = 'hscript-improved'; m", 'hscript-improved', null, true);
		assertScript("class M { public static var allow(get, never):Bool; private static function get_allow():Bool return true;} M.allow;", true, null, true);
	}

	function testEnum() {
		assertScript("enum E {INTEGER(i:Int); DECIMAL(f:Float); NULL;} var r = switch(E.INTEGER(10)) {case E.INTEGER(i): i; default: null;}; r", 10, null, true);
		assertScript("enum abstract HttpStatus(Int) { var NOTFOUND = 404; var OK = 200; } var s = HttpStatus.OK; s", 200, null, true);
		// for implicit int vals
		assertScript("enum abstract Numeric(Int) { var ZERO = 0; var TEN = 10; var ELEVEN; } Numeric.ELEVEN", 11);
	}

	function testCast() {
		assertScript('var a = cast b; a', 10, {b: 10});
		assertScript('cast(m, Map).get(1)', 64, {m: [1 => 64]}, true);
	}

	function testSwitchGuards() {
		assertScript('var a = 10; switch(b) {case 20 if(a > 10): a = 20; case 20: a = 5;}; a', 5, {b: 20});
		assertScript('enum TP { NUM(n:Float); STR(s:String); } var t = switch( TP.STR("abc") ) { case TP.STR(str) if(StringTools.contains(str, "a")): str; default: null; }; t', "abc", {"StringTools": StringTools}, true);
		assertScript('var a = 0xFF; var b = 0x101; var r = switch( c ) { case a if(a > c): a; case b if(b < c): b; default: 0x00;}; r', 0x00, {c: 0x100});
	}

	function testRegex() {
		assertScript('var email = ~/[A-Z0-9._%-]+@[A-Z0-9.-]+\\.[A-Z][A-Z][A-Z]*/i; email.match("support@codenamecrew.org")', true, null, false, true);
		assertScript('var r = ~/Hello your Computer has ([0-9]+) virus/; r.match(str); r.matched(1)', "10", {str: "Hello your Computer has 10 virus"}, false, true);
	}

	function testBypassAccessor() {
		final vars = {"BypassAccessor": TestBypassAccessor};
		assertScript('var a = new BypassAccessor(); @:bypassAccessor { a.a = "hii"; } a.amt', 0, vars);
		assertScript('var a = new BypassAccessor(); a.a = "hii"; a.amt', 1, vars);
		
		assertScript('function a() { @:bypassAccessor { return 1; }} a(); var b = new BypassAccessor(); b.a = "c"; b.amt', 1, vars);
		assertScript('while (true) { @:bypassAccessor { break; }} var b = new BypassAccessor(); b.a = "c"; b.amt', 1, vars);	
	}

	function testImportBlacklist() {
		hscript.Config.IMPORT_BLACKLIST.push("sys");
		hscript.Config.IMPORT_BLACKLIST.push("Sys");
		assertScript("var FileClass = null; try { var FileClass = sys.io.File; } catch(e:Dynamic) {}; FileClass", null, null, true);
		assertScript("var cwd = null; try { import Sys; cwd = Sys.getCwd(); } catch(e:Dynamic) {}; cwd", null);
		// local import blacklist
		assertScript("var strMap = try new haxe.ds.IntMap<Dynamic>() catch(e:Dynamic) null; strMap?.get(0)", null, null, false, false, ["haxe.ds.IntMap"]);
	}

	function testLambda() {
		assertScript("var f = (a, b) -> return a + b; f(16, 16)", 32);
		assertScript("var f = (a, b) -> {return a * b;}; f(16, 2)", 32);
		assertScript("var obj = {f1: () -> {return 32;}, f2: () -> {return 2;}}; obj.f1() * obj.f2()", 64);
		assertScript("TestLambdaClass.makeNumber(() -> {return 128;})", 128, {"TestLambdaClass": TestLambdaClass});
		assertScript("TestLambdaClass.makeSum((a, b) -> {return a + (b*2);}, 8, 16)", 40, {"TestLambdaClass": TestLambdaClass});
	}

	function testClassPathAccess() {
		assertScript("haxe.Json.stringify({name: 'hscript'})", '{"name":"hscript"}');
		assertScript('hscript.utils.UsingHandler.defaultExtension.exists("StringTools")', true);
		assertScript('hscript.Const.CNull', hscript.Expr.Const.CNull);
		assertScript('TestClass.DEFAULT_NUM', 0xFF);
		assertScript('TestEnum.ONE', TestEnum.ONE);
	}

	function testVarAfterEarlyExit() {
		for (exit in [
			"try { { throw 1; } } catch(e:Dynamic) {};",
			"for (i in 0...3) { if (i == 1) { continue; } };",
			"while (true) { if (true) { break; } };",
			"function f() { if (true) { return 1; } return 2; } f();",
			"function f() { if (true) { throw 1; } } try { f(); } catch(e:Dynamic) {};"
		])
			assertScript(exit + " var y = 5; function g() { return y; }; g()", 5);
	}

	function testBlockVarStaysInBlock() {
		for (code in [
			"try { throw 1; } catch(e:Dynamic) { var q = 1; }; q",
			"{ var q = 1; }; q",
			"for (i in 0...2) { if (i == 1) { q; } var q = 1; continue; }",
			"class A { public var a = { var q = 1; q; }; public function new() {} public function f() { return q; } } new A().f()"
		]) {
			var error:String = null;
			try assertScript(code, null) catch (e:Dynamic) error = Std.string(e);
			assertTrue(error != null && error.indexOf("q") >= 0);
		}
	}

	function testClosureScope() {
		assertScript("var fs = []; for (i in 0...3) { fs.push(function() return i); }; fs[0]() + fs[1]() * 10 + fs[2]() * 100", 210);
		assertScript("var f = null; if (true) { var k = 3; f = function() { k++; return k; }; }; f(); f()", 5);
		assertScript("var f = null; try { throw 'z'; } catch(e:Dynamic) { f = function() return e; }; f()", "z");
		assertScript("function f(x) { return function() { x++; return x; }; } var c = f(3); c(); c()", 5);
		// A parameter or a variable of a block is not the global of the same name
		assertScript("var x = 1; function f(x) { x = 9; } f(3); function g() { return x; } g()", 1);
		assertScript("var x = 1; { var x = 2; x = 3; }; function g() { return x; } g()", 1);
		assertScript("var x = 1; function f() { x = 9; } { var x = 2; f(); }; x", 9);
	}

	function testDefaultArguments() {
		assertScript("function f(a, c = 4) { return a + c; } f(1) + f(1, 1) * 10", 25, null, true);
		assertScript("function f(a, ?b, c = 4) { return a + c + (b ?? 10); } f(1) + f(1, 2) * 100", 715, null, true);
		assertScript("function f(c = 4) { c += 1; return c; } f(); f()", 5, null, true);
	}

	function testThrowDoesntLeakParam() {
		assertScript('
			function a(b) {
				var b = 12;
				throw "sure";
			}

			var b = 1;
			try {
				a(621);
			} catch (e) {}
			b;
		', 1);
	}

	static function main() {
		#if ((haxe_ver < 4) && php)
		// uncaught exception: The each() function is deprecated. This message will be suppressed on further calls (errno: 8192)
		// in file: /Users/travis/build/andyli/hscript/bin/lib/Type.class.php line 178
		untyped __php__("error_reporting(E_ALL ^ E_DEPRECATED);");
		#end

		var runner = new TestRunner();
		runner.add(new TestHScript());
		//runner.add(new TestHScript(true)); // TODO: JS Interp
		var succeed = runner.run();

		#if sys
			Sys.exit(succeed ? 0 : 1);
		#elseif flash
			flash.system.System.exit(succeed ? 0 : 1);
		#else
			if (!succeed)
				throw "failed";
		#end
	}

	function testControlFlow() {
		// As statements, without an exception
		assertScript("function f(x) { if(x > 1) return 'a'; else { if(x == 1) return 'b'; } return 'c'; } f(2) + f(1) + f(0);", 'abc');
		assertScript("function f() { for(i in 0...9) { if(i == 2) continue; if(i == 5) return i; } return -1; } f();", 5);
		assertScript("function f() { var s = 0; for(i in 0...3) for(j in 0...3) { if(j == 1) break; s += 10 * i + 1; } return s; } f();", 33);
		assertScript("function f() { var i = 0; while(true) { i++; if(i == 3) break; } do { i++; if(i < 7) continue; return i; } while(true); return 0; } f();", 7);
		assertScript("function f(x) { switch(x) { case 1: return 'one'; case 2: default: return 'other'; } return 'none'; } f(1) + f(2) + f(3);", 'onenoneother');
		assertScript("var s = 0; for(i in 0...5) switch(i) { case 1: continue; case 3: break; default: s += i; } s;", 2);
		assertScript("function f() { try { return 1; } catch(e:Dynamic) { return 2; } return 3; } f();", 1);
		assertScript("function f() { try { throw 1; } catch(e:Dynamic) { return 2; } return 3; } f();", 2);
		assertScript("function f() { for(i in 0...3) try { if(i == 1) break; } catch(e:Dynamic) {} return 'after'; } f();", 'after');
		assertScript("function f() { return; return 1; } f();", null);
		// A call in the value of a return, and one that is thrown away
		assertScript("function g(n) { return n < 2 ? n : g(n - 1) + g(n - 2); } g(10);", 55);
		assertScript("function g() { for(i in 0...2) return 5; } function f() { g(); var x = g(); g(); return x + 1; } f();", 6);
		// Inside of expressions
		assertScript("function f(x) { var y = x ?? return 'null'; return y; } f(null) + f('a');", 'nulla');
		assertScript("function f(x) { var y = if(x) { return 1; } else 2; return y + 10; } f(true) + f(false);", 13);
		assertScript("function f() { var y = [for(i in 0...5) { if(i == 2) return 'left'; i; }]; return y; } f();", 'left');
		assertScript("var s = 0; for(i in 0...5) { var y = i == 3 ? break : i; s += y; } s;", 3);
		assertScript("var s = 0; for(i in 0...5) { var y = switch(i) { case 3: continue; default: i; }; s += y; } s;", 7);
		assertScript("function f() { var y = { while(true) { return 4; } 1; }; return y; } f();", 4);
		// Blocks give their last value, and what was declared in them is gone after leaving early
		assertScript("var y = { 1; if(true) 2; }; y;", 2);
		assertScript("var v = 1; function f() { for(i in 0...2) { var v = 5; if(i == 1) break; } return v; } f() + v;", 2);
		// An error between the two leaves nothing behind
		assertScript("function bad() { for(i in 0...2) { throw 'x'; } } function f() { try { bad(); } catch(e:Dynamic) {} var s = 0; for(i in 0...3) s += i; return s; } f();", 3);
	}

	function testFoundWithHxScriptCases() {
		assertScript("function f() { function fib(n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); } return fib(10); } f();", 55);
		assertScript("var d = 'abc'; cast(d).length + cast(d, String).length + (cast d).length;", 9, null, true);
		assertScript("class A { public var n = 1; public function new(n) { this.n = n; } } class B extends A {} class C {} new B(4).n;", 4, null, true);
	}

	function testRestAndBind() {
		assertScript("function f(...r) { return r.length; } f() + '' + f(1) + f(1, 2, 3);", '013', null, true);
		assertScript("function f(a, ?b, ...r:Int) { return a + '|' + b + '|' + r.join(','); } f(1) + ' ' + f(1, 2) + ' ' + f(1, 2, 3, 4);", '1|null| 1|2| 1|2|3,4', null, true);
		assertScript("function f(a, b, c) { return a + b + c; } var l = [2, 3]; f(1, ...l);", 6, null, true);
		assertScript("function f(...r) { return r.join(''); } function g(...r) { return f(0, ...r); } g(1, 2);", '012', null, true);
		assertScript("var failed = false; try { (function(a, ...r) return a)(); } catch(e:Dynamic) failed = true; failed;", true, null, true);
		assertScript("function f(a, b) { return a * 10 + b; } var g = f.bind(4); g(2);", 42);
		assertScript("function f(a, b) { return a * 10 + b; } var g = f.bind(_, 4); g(2) + g(3);", 58);
		assertScript("function f(a, b) { return a * 10 + b; } var x = 1; var g = f.bind(x, 2); x = 9; g();", 12);
		assertScript("var h = o.sum.bind(1); h(2);", 3, {o: {sum: function(a:Int, b:Int) return a + b}});
		assertScript("o.bind(3);", 6, {o: {bind: function(a:Int) return a * 2}});
	}

	function testRegexAndTypedef() {
		assertScript("~/[0-9]+/.match('ab12');", true, null, false, true);
		assertScript("[~/a/i, ~/B/].length + ~/b/gi.replace('abB', 'x');", '2axx', null, false, true);
		assertScript("var r = ~/(l+)o/; r.match('hello'); r.matched(1);", 'll', null, false, true);
		assertScript("typedef A = { var a:Int; } typedef B = Int; var t:A = {a: 3}; t.a;", 3, null, true);
		var parser = new hscript.Parser();
		parser.allowTypes = true;
		var failed = false;
		try parser.parseString("typedef B = Int var x = 1;") catch(e:Dynamic) failed = true;
		assertTrue(failed);
	}

	function testClassesAndInterfaces() {
		var animals = "interface Named { var name:String; function talk(?a:Int):String; } interface Pet extends Named {} class Animal { public function new() {} } class Cat extends Animal implements Pet { public function talk() return 'meow'; } class Rock {} ";
		assertScript(animals + "var c = new Cat(); [c is Cat, c is Animal, c is Pet, c is Named, c is Rock, new Animal() is Cat].join(',');", 'true,true,true,true,false,false', null, true);
		assertScript(animals + "0; [Std.isOfType(new Cat(), Animal), Std.isOfType(new Cat(), Named), Std.isOfType(3, Cat), Std.isOfType(3, Int)].join(',');", 'true,true,false,true', {Std: Std, Int: Int}, true);
		assertScript(animals + "Type.getClassName(Type.getClass(new Cat())) + Type.createInstance(Cat, []).talk();", 'Catmeow', {Type: Type}, true);
		assertScript(animals + "function f(x) { try { throw x; } catch(e:Rock) { return 'rock'; } catch(e:Named) { return 'named'; } catch(e:Int) { return 'int'; } catch(e:Dynamic) { return 'other'; } } f(new Cat()) + f(new Rock()) + f(3) + f('a');", 'namedrockintother', null, true);
		assertScript("class A { public function new() {} public function toString() return 'me'; } class B extends A {} class C {} 'x' + new A() + new B() + new C();", 'xmemeC', null, true);
		assertScript("abstract class A { var n = 2; public function new() {} abstract public function f():Int; public function twice() return f() * n; } class B extends A { var m = 21; public function f():Int return m; } new B().twice();", 42, null, true);
		assertScript("class A { public var s = ''; public function new() { s = name(); } public function name() return 'a'; } class B extends A { var n = 'b'; override function name() return n + super.name(); } class C extends B { override function name() return 'c' + super.name(); } new C().s;", 'cba', null, true);
		assertScript("class A { public var a:Int; public var b:Float; public var c:Bool; public var d:String; public static var e:Int; public function new() {} } var x = new A(); '' + x.a + x.b + x.c + x.d + A.e;", '00falsenull0', null, true);
		assertScript("class A { public dynamic function f() return 'old'; public function new() {} } var x = new A(); var r = x.f(); x.f = function() return 'new'; r + x.f();", 'oldnew', null, true);
	}

	function testIterators() {
		assertScript("class Count { var n:Int; public function new(n) this.n = n; public function hasNext() return n > 0; public function next() return n--; } var s = ''; for(i in new Count(3)) s += i; s;", '321', null, true);
		assertScript("class Bag { var l = [1, 2, 3]; public function new() {} public function iterator() return l.iterator(); } var s = 0; for(v in new Bag()) s += v; s + [for(v in new Bag()) v].length;", 9, null, true);
		assertScript("class Bag { var l = ['a', 'b']; public function new() {} public function keyValueIterator() return l.keyValueIterator(); } var s = ''; for(k => v in new Bag()) s += k + v; s;", '0a1b', null, true);
	}

	function testStaticLocals() {
		assertScript("function f() { static var n = 0; n++; return n; } f(); f(); f();", 3);
		assertScript("function f() { static var n = 1; n *= 2; return n; } function g() { static var n = 5; return n++; } f(); g(); '' + f() + g();", '46');
		assertScript("class A { public function new() {} public function f() { static var n = 0; return ++n; } public static function g() { var l = [for(i in 0...3) { var j = i; j; }]; return l.join(''); } } new A().f(); '' + new A().f() + A.g();", '2012', null, true);
	}

	function testPatterns() {
		var e = "enum E { A; B(n:Int, ?s:String); C(e:E); } ";
		assertScript(e + "function f(e) return switch(e) { case A: 1; case B(1 | 2): 2; case B(_, 'x'): 3; case C(B(n)) if(n > 5): n; case C(A | C(_)): 4; case all = B(n): n + all.getIndex(); default: 0; } 0; [f(A), f(B(2)), f(B(3, 'x')), f(C(B(9))), f(C(A)), f(C(C(A))), f(B(30)), f(C(B(1)))].join(',');", '1,2,3,9,4,4,31,0', null, true);
		assertScript(e + "0; [B(1).equals(B(1)), B(1).equals(B(2)), C(B(1)).equals(C(B(1))), B(1).match(B(_)), C(B(1)).match(C(B(2)))].join(',');", 'true,false,true,true,false', null, true);
		assertScript(e + "B(3, 'x').getName() + B(3).getIndex() + B(3, 'x').getParameters().length + E.getConstructors().join('') + E.createByName('B', [7]).getParameters()[0];", 'B12ABC7', null, true);
		assertScript("function f(x) return switch(x) { case [1, 2 | 3]: 'a'; case {k: 1}: 'b'; case null: 'd'; case _ * 2 => 8: 'c'; case var n: 'n' + n; } var n = 5; f([1, 3]) + f({k: 1}) + f(4) + f(null) + f(6);", 'abcdn6', null, true);
		assertScript("enum abstract Speed(Int) from Int to Int { var Slow = 1; var Fast; } function f(s) return switch(s) { case Slow: 's'; case Fast: 'f'; default: '?'; } f(Speed.Fast) + f(1) + f(5);", 'fs?', null, true);
		assertScript("enum Maybe<T> { None; Some(v:T); } switch(Some(3)) { case Some(v): v; case None: 0; }", 3, null, true);
	}

	function testStringValues() {
		assertScript("var a = 1, b = 2; '$a$b' + '|' + 'x $$5 $a' + '|' + '5$ $';", '12|x $5 1|5$ $');
	}

	function testErrors() {
		function check(code:String, wanted:String, ?pos:haxe.PosInfos) {
			var parser = new hscript.Parser();
			parser.allowTypes = true;
			var interp = new Interp();
			var text = null;
			try {
				var program = parser.parseString(code, "a.hx");
				interp.addSource(code);
				interp.execute(program);
			} catch(e:Dynamic) text = interp.describe(e);
			#if hscriptPos
			assertEquals(wanted, text, pos);
			#else
			assertTrue(text != null, pos);
			#end
		}
		check("var health = 1;\n\thelth = health + helth;", 'a.hx:2: Unknown variable "helth". Did you mean health?\n    helth = health + helth;\n                     ^');
		check("var o = {player: 1};\no.plaeyr.x;", "a.hx:2: Cannot get x, o.plaeyr is null. Did you mean player?\n    o.plaeyr.x;\n    ^");
		check("var o = {play: null};\no.stop();", "a.hx:2: Cannot call o.stop, it does not exist or is null\n    o.stop();\n    ^");
		check("var a = 1\nvar b = 2;", 'a.hx:1: Missing ";" after this\n    var a = 1\n            ^');
		check("f(1;", 'a.hx:1: Missing ")" before ";"\n    f(1;\n       ^');
		check("if (true) {\n", "a.hx:2: The script ends too early, something isn't closed, like a { or (");
		check("function f(a, b) {}\nf(1);", "a.hx:2: f needs 2 arguments, it got 1\n    f(1);\n      ^");
		check("var n = 1;\nvar s = 'a ${n + m}';", 'a.hx:2: Unknown variable "m"\n    var s = \'a $${n + m}\';\n            ^');
		check("class A { public static var speed = 1; }\nA.sped;", 'a.hx:2: The class A has no field "sped". Did you mean speed?\n    A.sped;');
		assertScript("var r = ''; try { nope; } catch(e) { r = e.message; } try { throw 'x'; } catch(e:haxe.Exception) { r += '|' + e.message; } r.split('Unknown').length + r.split('|')[1];", '2x', null, true);
	}

}
@:build(hscript.macros.ClassExtendMacro.build())
class TestClass {
	public static var DEFAULT_NUM:Int = 0xFF;
	private var a:Int;
	private var b:Int;
	public function new(a:Int, b:Int) {
		this.a = a;
		this.b = b;
	}

	public function getSum() {
		return a + b;
	}

	public function getCustomSum(func:Void->Int):Int{
		return func();
	}
}
class TestBypassAccessor {
	public var a(default, set):String = "";
	public var amt = 0;
	function set_a(v) {
		amt++;
		return a = v;
	}
	function new() {}
}
class TestLambdaClass {
	public static function makeNumber(f:Void->Int):Int {
		return f();
	}

	public static function makeSum(f:Int->Int->Int, a:Int, b:Int):Int {
		return f(a, b);
	}
}

@:keep
enum TestEnum {
	ONE;
	TWO;
}