package hscript.macros;

#if macro
import Type.ValueType;
import haxe.macro.ComplexTypeTools;
import haxe.macro.Expr;
import haxe.macro.Context;
import haxe.macro.Printer;
import haxe.macro.Compiler;

using Lambda;
using StringTools;

class AbstractHandler {
	public static var modifiedClasses:Array<String> = [];

	public static function init() {
		#if HSCRIPT_ABSTRACT_SUPPORT
		#if !display
		if(Context.defined("display")) return;
		for(apply in Config.ALLOWED_ABSTRACT_AND_ENUM) {
			Compiler.addGlobalMetadata(apply, '@:build(hscript.macros.AbstractHandler.build())');
		}
		#end
		#end
	}

	public static function build():Array<Field> {
		var fields = Context.getBuildFields();
		var clRef = Context.getLocalClass();
		if (clRef == null) return fields;
		var cl = clRef.get();

		if (/* cl.name.startsWith("Flx") && */ cl.name.endsWith("_Impl_") && cl.params.length <= 0 && !cl.meta.has(":multiType") && !cl.name.contains("_HSC")) {
			var metas = cl.meta.get();

			var trimEnum = cl.name.substr(0, cl.name.length - 6);

			var key = cl.module;
			var fkey = cl.module + "." + trimEnum;
			if(key == "lime.system.Locale") return fields; // Error: Unknown identifier : currentLocale, Due to Func
			if(key == "cpp.Function") return fields; // Error: Unknown identifier : nativeGetProcAddress, Due to Func
			if(key == "haxe.ds.Vector") return fields; // Error: haxe.ds._Vector.VectorData<blit.T> has no field blit, Due to Func
			if(key == "haxe.display.Display") return fields; // Error: haxe.display.DisplayItemKind<haxe.display.DisplayLiteral<Dynamic>> has no field Null, Due to Func
			if(key == "cpp.Callable") return fields; // Error: cpp.Function.fromStaticFunction must be called on static function, Due to Func
			if(key == "haxe.display.JsonAnonStatusKind") return fields; // Error: cannot initialize a variable of type 'char *' with an rvalue of type 'const char *', Due to Func
			if(key == "cpp.CharStar") return fields; // Error: cannot initialize a variable of type 'char *' with an rvalue of type 'const char *', Due to Func
			if(Config.DISALLOW_ABSTRACT_AND_ENUM.contains(cl.module) || Config.DISALLOW_ABSTRACT_AND_ENUM.contains(fkey)) return fields;
			if(cl.module.contains("_")) return fields; // Weird issue, sorry
			switch(cl.kind) { // Every _Impl_ class is private, so check the abstract itself
				case KAbstractImpl(a) if(a.get().isPrivate): return fields; // Scripts cannot reach private abstracts, and their shadow classes would clash with other modules' ones
				default:
			}

			var fqName = cl.module + "." + cl.name;
            if (modifiedClasses.contains(fqName))
				return fields;
            modifiedClasses.push(fqName);

			var shadowClass = macro class {

			};
			shadowClass.kind = TDClass();
			shadowClass.params = switch(cl.params.length) {
				case 0:
					null;
				case 1:
					[{
						name: "T",
					}];
				default:
					[for(k=>e in cl.params) {
						name: "T" + Std.int(k+1)
					}];
			};
			shadowClass.name = '${cl.name.substr(0, cl.name.length - 6)}_HSC';

			var imports = Context.getLocalImports().copy();
			Utils.setupMetas(shadowClass, imports);
			//trace(cl.module);

			var overloads:Map<String, Array<Expr>> = [];
			var isOnClass = switch(cl.kind) {
				case KAbstractImpl(a): a.get().params.length == 0 && !a.get().meta.has(":multiType") && haxe.macro.TypeTools.follow(a.get().type).match(TInst(_, _));
				default: false;
			}

			for(f in fields)
				switch(f.kind) {
					case FFun(fun) if (f.name == "_new"):
						// Scripts would get an empty shadow class out of `new`, so this makes the real thing
						if (!f.access.contains(APublic)) continue;
						switch(cl.kind) {
							case KAbstractImpl(a) if(a.get().meta.has(":multiType")): continue; // Its class depends on the type parameters
							default:
						}
						var path:TypePath = {pack: [], name: trimEnum};
						shadowClass.fields.push(makeField("hnew", f.pos, makeBody(f, fun, args -> macro @:privateAccess new $path($a{args}))));
					case FFun(fun) if (isOnClass && !f.access.contains(AStatic)):
						// The class it's made of doesn't have its methods, so scripts get them from here
						if (!f.access.contains(APublic) || f.access.contains(AMacro) || f.name.startsWith("get_") || f.name.startsWith("set_") || f.meta.exists(m -> [":op", ":from", ":to", ":arrayAccess"].contains(m.name))) continue;
						if (fun.params != null && fun.params.length > 0) continue;
						var name = f.name, type = TPath({pack: [], name: trimEnum});
						var call = args -> macro @:privateAccess (cast self:$type).$name($a{args});
						if (f.access.contains(AOverload)) {
							if (!overloads.exists(name)) overloads.set(name, []);
							// The ones that take a class can be told apart, so they go before those that take an abstract
							var classes = [for(a in fun.args) a.type == null ? null : switch(haxe.macro.TypeTools.follow(Context.resolveType(a.type, f.pos))) {
								case TInst(_.get() => c, _): c.pack.concat([c.name]).join(".");
								default: null;
							}];
							var kinds = [for(i => a in fun.args) classes[i] ?? getKind(a)];
							var body = macro if(args.length >= $v{getRequired(fun)} && hscript.Tools.areArguments(args, $v{kinds})) ${makeBody(f, fun, call, true)};
							if (classes.exists(c -> c != null)) overloads.get(name).unshift(body);
							else overloads.get(name).push(body);
						}
						else shadowClass.fields.push(makeField("hcall_" + name, f.pos, makeBody(f, fun, call), true));
					case FFun(fun):
						if (f.access.contains(AStatic)) {
							if (fun.expr != null) {
								fun.expr = macro @:privateAccess $e{fun.expr};
								shadowClass.fields.push(f);

								/*var trimEnum = cl.name.substr(0, cl.name.length - 6);

								var returns:Bool = !fun.ret.match(TPath({name: "Void"}));

								var name = f.name;

								var arguments = fun.args == null ? [] : [for(a in fun.args) macro $i{a.name}];

								var expr:Expr = Context.parse('${returns?"return " : ""} $trimEnum.$name(${[for(a in fun.args) a.name].join(", ")})', f.pos);

								var func:Function = {
									ret: fun.ret,
									params: fun.params.copy(),
									expr: expr,
									args: fun.args.copy()
								};

								var field:Field = {
									pos: f.pos,
									name: f.name,
									meta: f.meta,
									kind: FFun(func),
									doc: null,//f.doc,
									access: [APublic, AStatic]
								}
								shadowClass.fields.push(field);*/
							}
						}
					case FProp("get", _, _, _) if (isOnClass && !f.access.contains(AStatic) && f.access.contains(APublic)):
						var name = f.name, type = TPath({pack: [], name: trimEnum});
						shadowClass.fields.push({
							pos: f.pos,
							name: "hget_" + name,
							kind: FFun({args: [{name: "self", type: macro:Dynamic}], ret: macro:Dynamic, expr: macro return (cast self:$type).$name}),
							access: [APublic, AStatic]
						});
					case FProp(get, set, t, e):
						if (get == "default" && (set == "never" || set == "null")) {
							shadowClass.fields.push(f);
						}
					case FVar(t, e):
						if (f.access.contains(AStatic) || cl.meta.has(":enum") || f.name.toUpperCase() == f.name) {
							var name:String = f.name;
							var enumType:String = cl.name;
							var pack = cl.module.split(".");

							//trace(pack, cl.name, name, cl.module);

							if(pack[pack.length - 1] == trimEnum)
								pack.pop();

							var complexType:ComplexType = t;
							if(complexType == null && e != null) {
								complexType = switch(e.expr) {
									case EConst(CRegexp(_)): TPath({ name: "EReg", pack: [] });

									default: null;
								}
							}
							if(complexType == null) {
								complexType = TPath({
									name: trimEnum,
									pack: [],//pack
								});
							}

							var code = Context.parse('@:privateAccess ($trimEnum.$name)', f.pos); // '${pack.join(".")}.${trimEnum}.$name'

							var field:Field = {
								pos: f.pos,
								name: f.name,
								meta: f.meta,
								kind: FVar(null, code),
								doc: f.doc,
								access: [APublic, AStatic]
							}

							shadowClass.fields.push(field);
						}
					default:
				}

			for(name => bodies in overloads) {
				bodies.push(macro throw "Wrong arguments for " + $v{name});
				shadowClass.fields.push(makeField("hcall_" + name, cl.pos, macro $b{bodies}, true));
			}

			//var printer = new Printer();
			//for(field in shadowClass.fields)
			//	trace(printer.printField(field));

			Context.defineModule(cl.module, [shadowClass], imports);
		}

		return fields;
	}

	/** Calls something with an array of arguments, for any amount of the optional ones. **/
	static function makeBody(f:Field, fun:Function, call:Array<Expr>->Expr, isTyped:Bool = false):Expr {
		var required = getRequired(fun);
		var kinds = [for(a in fun.args) a.opt || a.value != null ? getKind(a) : ""];
		inline function create(count:Int):Expr {
			var e = call([for(i in 0...count) {
				var type = fun.args[i].type;
				isTyped && type != null ? macro (args[$v{i}]:$type) : macro args[$v{i}];
			}]);
			return macro return hscript.macros.VoidMacro.valueOf($e);
		}
		var cases:Array<Case> = [for(count in required...fun.args.length) {values: [macro $v{count}], expr: create(count)}];
		var last = create(fun.args.length);
		var body = cases.length == 0 ? last : {expr: ESwitch(macro args.length, cases, last), pos: f.pos};
		if (kinds.length - required < 2) return body;
		return macro {
			args = hscript.Tools.fitArguments(args, $v{kinds});
			$body;
		};
	}

	static function makeField(name:String, pos:Position, body:Expr, hasSelf:Bool = false):Field {
		var args:Array<FunctionArg> = [{name: "args", type: macro:Array<Dynamic>}];
		if (hasSelf) args.unshift({name: "self", type: macro:Dynamic});
		return {pos: pos, name: name, kind: FFun({args: args, ret: macro:Dynamic, expr: body}), access: [APublic, AStatic]};
	}

	static function getRequired(fun:Function):Int {
		var required = 0;
		for(i => a in fun.args) if (!a.opt && a.value == null) required = i + 1; // Optional ones can come before
		return required;
	}

	static function getKind(a:FunctionArg):String {
		return switch(a.type) {
			case TPath({name: "Null", params: [TPType(TPath({name: name}))]}) | TPath({name: name}): name;
			default: a.value == null ? "Dynamic" : switch(a.value.expr) {
				case EConst(CInt(_)): "Int";
				case EConst(CFloat(_)): "Float";
				default: "Dynamic";
			}
		}
	}
}
#end
