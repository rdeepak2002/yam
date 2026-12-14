"""Evaluate a small drawing language expressed in Python syntax.

Only walk known nodes. No Python execution, object traversal or module loading.
Keep the language deliberately independent of the process sandbox.
"""
import ast
import math
import operator

BINARY = {ast.Add: operator.add, ast.Sub: operator.sub, ast.Mult: operator.mul,
          ast.Div: operator.truediv, ast.FloorDiv: operator.floordiv, ast.Mod: operator.mod}
COMPARISON = {ast.Eq: operator.eq, ast.NotEq: operator.ne, ast.Lt: operator.lt,
              ast.Gt: operator.gt, ast.LtE: operator.le, ast.GtE: operator.ge}


def bounded(value):
    if type(value) in (float, int) and not -1e12 <= value <= 1e12:
        raise ValueError("Theme number out of range.")
    if type(value) in (str, list, dict) and len(value) > 4096:
        raise ValueError("Theme value too large.")
    return value


def counted(*args):
    result = range(*args)
    if len(result) > 256:
        raise ValueError("Use at most 256 steps per loop.")
    return result


class Program:
    def __init__(self, source, api):
        if not isinstance(source, str) or len(source) > 65536:
            raise ValueError("Use a theme source of at most 64 KiB.")
        self.api = dict(api, range=counted, len=len, min=min, max=max, abs=abs,
                        sin=math.sin, cos=math.cos, int=int, round=round)
        self.setup = []
        self.body = None
        tree = ast.parse(source)
        if sum(1 for _ in ast.walk(tree)) > 4096:
            raise ValueError("Theme is too complex.")
        for node in tree.body:
            if isinstance(node, ast.ImportFrom) and node.module == "yam_theme" and not node.level:
                if all(a.name in self.api and not a.asname for a in node.names):
                    continue
            if isinstance(node, ast.FunctionDef) and node.name == "render" and not node.decorator_list:
                if self.body is None and [a.arg for a in node.args.args] == ["state"]:
                    self.body = node.body
                    continue
            if isinstance(node, (ast.Assign, ast.Expr)):
                self.setup.append(node)
                continue
            raise ValueError("Only drawing commands and def render(state) are supported.")
        if self.body is None:
            raise ValueError("Missing def render(state).")

    def render(self, state):
        self.locals = {"state": state}
        self.budget = 20000
        self.block(self.setup)
        result = self.block(self.body)
        if not isinstance(result, dict) or "layers" not in result:
            raise ValueError("Return a scene from render(state).")
        return result

    def tick(self):
        self.budget -= 1
        if self.budget < 0:
            raise ValueError("Theme exceeded its operation limit.")

    def block(self, body):
        for node in body:
            self.tick()
            if isinstance(node, ast.Assign) and len(node.targets) == 1 and isinstance(node.targets[0], ast.Name):
                self.locals[node.targets[0].id] = self.expr(node.value)
            elif isinstance(node, ast.Expr):
                self.expr(node.value)
            elif isinstance(node, ast.Return):
                return self.expr(node.value)
            elif isinstance(node, ast.If):
                value = self.block(node.body if self.expr(node.test) else node.orelse)
                if value is not None:
                    return value
            elif isinstance(node, ast.For) and isinstance(node.target, ast.Name) and not node.orelse:
                values = self.expr(node.iter)
                if not isinstance(values, (range, list)) or len(values) > 256:
                    raise ValueError("Loop over a range or short list.")
                for item in tuple(values):
                    self.locals[node.target.id] = item
                    value = self.block(node.body)
                    if value is not None:
                        return value
            else:
                raise ValueError(f"Unsupported statement on line {node.lineno}.")

    def expr(self, node):
        self.tick()
        if isinstance(node, ast.Constant) and type(node.value) in (str, bool, int, float, type(None)):
            return bounded(node.value)
        if isinstance(node, ast.Name):
            return self.locals[node.id]
        if isinstance(node, (ast.List, ast.Tuple)):
            return [self.expr(n) for n in node.elts]
        if isinstance(node, ast.Dict):
            return {self.expr(k): self.expr(v) for k, v in zip(node.keys, node.values)}
        if isinstance(node, ast.Subscript):
            return self.expr(node.value)[self.expr(node.slice)]
        if isinstance(node, ast.IfExp):
            return self.expr(node.body if self.expr(node.test) else node.orelse)
        if isinstance(node, ast.BoolOp):
            if isinstance(node.op, ast.And):
                return all(self.expr(v) for v in node.values)
            return any(self.expr(v) for v in node.values)
        if isinstance(node, ast.UnaryOp):
            v = self.expr(node.operand)
            if isinstance(node.op, ast.Not):
                return not v
            if isinstance(node.op, ast.USub):
                return -v
        if isinstance(node, ast.Compare) and len(node.ops) == 1:
            return COMPARISON[type(node.ops[0])](self.expr(node.left), self.expr(node.comparators[0]))
        if isinstance(node, ast.BinOp):
            a, b = self.expr(node.left), self.expr(node.right)
            if isinstance(node.op, ast.Add) and type(a) is str and type(b) is str:
                return bounded(a + b)
            if type(a) in (int, float) and type(b) in (int, float):
                return bounded(BINARY[type(node.op)](a, b))
        if isinstance(node, ast.Call):
            return bounded(self.call(node))
        raise ValueError(f"Unsupported expression on line {node.lineno}.")

    def call(self, node):
        args = []
        for arg in node.args:
            if isinstance(arg, ast.Starred):
                items = self.expr(arg.value)
                if type(items) is not list or len(items) > 64:
                    raise ValueError("Expand at most 64 list items.")
                args.extend(items)
            else:
                args.append(self.expr(arg))
        kwargs = {k.arg: self.expr(k.value) for k in node.keywords}
        if isinstance(node.func, ast.Name) and node.func.id in self.api:
            return self.api[node.func.id](*args, **kwargs)
        if isinstance(node.func, ast.Attribute):
            obj = self.expr(node.func.value)
            name = node.func.attr
            if name == "get" and type(obj) is dict:
                return obj.get(*args)
            if name == "append" and type(obj) is list and len(obj) < 256:
                return obj.append(*args)
            if type(obj) is self.api["Sprite"]:
                if name == "rect":
                    return obj.rect(*args, **kwargs)
                if name == "stamp":
                    return obj.stamp(*args, **kwargs)
        raise ValueError(f"Unsupported command on line {node.lineno}.")
