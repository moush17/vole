# The 66 programs. Each one is a function of `defgpu` that runs in Elixir, and a compute shader that runs the same function on the card.
defmodule ProgramWord do
  @doc "`program name do ... end`: a function `name(a :: vec4, b :: vec4, n :: uvec4)` that gives `{vec4, uvec4}`, and the shader `name` with one member of the group for each row."
  defmacro program(name, do: body) do
    [a, b, n] = for v <- [:a, :b, :n], do: Macro.var(v, nil)
    quote do
      defgpu unquote(:"#{name}_of")(unquote(a) :: vec4, unquote(b) :: vec4, unquote(n) :: uvec4) do
        # Not each program uses all three.
        _ = unquote(a)
        _ = unquote(b)
        _ = unquote(n)
        unquote(body)
      end
      defshader :compute, unquote(name)(p :: push(Programs.Push)), size: 16 do
        row = p.rows[local_index()]
        {x, n} = unquote(:"#{name}_of")(row.a, row.b, row.n)
        store(p.out[local_index()], %Programs.Out{x: x, n: n})
      end
    end
  end

  # The rules are those of "Precision of SPIR-V Instructions" in the specification of Vulkan, as `{part of the value, absolute}`. Where an operation inherits, this is what follows for the arguments of the program.
  @near {1.0e-5, 0.0}
  @limits %{
    # |error| <= 2^-11 between -pi and pi.
    sines: {0.0, 1 / 2048},
    # sin / cos with both errors, for arguments up to 1: 2^-11 * (1 + 1.56) / 0.54.
    tangent: {0.0, 2.4e-3},
    # atan2 has 4096 ULP, and an ULP is at most 2^-23 of the value. asin and acos come from atan2 and a square root.
    turns: {1 / 2048, 0.0},
    # Between 0.5 and 2 the error of a logarithm is under 2^-21, and else 3 ULP.
    logarithms: {1.0e-5, 1 / 2_097_152},
    # (exp(x) - exp(-x)) / 2, so near 0 the errors of two exp stay: 5 ULP for arguments up to 1. tanh divides by 1 or more.
    hyperbolic: {1.0e-5, 6.0e-7},
    # log(x + sqrt(x * x + 1)): for x = -3 the sum is 0.16 with an error of 2 ULP of 3, that is 4.8e-7, and log makes 3.0e-6 of it.
    areas: {1.0e-5, 3.5e-6},
    # The rounding to 16 bits can go up or down: 1 ULP of 10 bits.
    half: {1 / 1024, 0.0}
  }
  def limits, do: @limits
  def near, do: @near
end

defmodule Programs do
  use Vole.Shader
  import ProgramWord, only: [program: 2]

  defgpustruct Row, a: vec4, b: vec4, n: uvec4
  defgpustruct Out, x: vec4, n: uvec4
  defgpustruct Push, rows: address(Row), out: address(Out)
  defgpustruct Pair, one: vec2, count: u32
  defgpustruct Box, pairs: array(Pair, 2), turn: mat2, all: u32

  @doc "What the shaders read. The edges: 0, numbers under 0, 3.0e38 and 1.0e-30, and whole numbers at the ends of `u32` and `i32`."
  def rows do
    for {a, b, n} <- [
      {{0.0, 0.0, 0.0, 0.0}, {0.0, 0.0, 0.0, 0.0}, {0, 0, 0, 0}},
      {{1.0, 2.0, 3.0, 4.0}, {0.5, 0.25, 2.0, 8.0}, {1, 2, 3, 4}},
      {{-1.0, -2.5, 3.5, -4.25}, {1.0, -1.0, 0.75, -3.0}, {5, 0xFFFFFFFF, 7, 0xFFFFFFFE}},
      {{0.5, 1.5, 2.5, -0.5}, {-1.5, -2.5, 0.1, 0.9}, {0xFFFFFFFF, 0xFFFFFFFF, 0xFFFFFFFF, 0xFFFFFFFF}},
      {{0.1, 0.2, 0.3, 0.4}, {-0.4, 0.3, -0.2, 0.1}, {0x80000000, 1, 0x7FFFFFFF, 2}},
      {{-0.7, 0.7, -0.99, 0.99}, {3.0, -3.0, 5.0, -5.0}, {0x7FFFFFFF, 0x7FFFFFFF, 0x80000000, 0x80000000}},
      {{10.0, -20.0, 100.0, -1000.0}, {7.0, 11.0, 13.0, 17.0}, {10, 100, 1000, 10000}},
      {{1.0e6, -1.0e6, 123456.789, -0.001}, {1.0e-3, 1.0e-3, 2.0, 3.0}, {123456789, 987654321, 0xDEADBEEF, 0xCAFEBABE}},
      {{16777216.0, 16777215.0, 8388607.5, -8388608.0}, {1.0, 1.0, 0.5, 1.0}, {65535, 65536, 65537, 0xFFFF0000}},
      {{1.0e18, -1.0e18, 1.0e10, -1.0e10}, {1.0, 2.0, 3.0, 4.0}, {0x55555555, 0xAAAAAAAA, 0x0F0F0F0F, 0xF0F0F0F0}},
      {{3.0e38, -3.0e38, 1.0e-30, -1.0e-30}, {1.0, 1.0, 1.0, 1.0}, {0x80000001, 0x7FFFFFFE, 0xFFFFFFFD, 3}},
      {{3.14159265, -3.14159265, 1.57079633, 2.71828183}, {1.0, 0.0, 1.0, 0.0}, {31, 32, 33, 64}},
      {{0.0, 1.0, 0.0, -1.0}, {1.0, 0.0, -1.0, 0.0}, {0, 1, 0, 1}},
      {{5.0, 4.0, 3.0, 2.0}, {5.0, 3.0, 4.0, 2.0}, {17, 13, 11, 7}},
      {{-5.5, 6.5, -7.5, 8.5}, {2.0, 2.0, -2.0, -2.0}, {255, 256, 127, 128}},
      {{0.333333, 0.666667, 0.999999, 1.000001}, {0.123, 0.456, 0.789, 0.012}, {0xFFFFFFF0, 0x10, 0x12345678, 0x87654321}}
    ], do: %Row{a: a, b: b, n: n}
  end

  # The name of a limit of `ProgramWord.limits/0`, for the programs that need one.
  def limit(name), do: %{sines: :sines, tangent: :tangent, arcs: :turns, angles: :turns, logarithms: :logarithms, hyperbolic: :hyperbolic, areas: :areas, halves: :half}[name]

  # --- operators ---
  program :plus, do: {a + b, n + n.yzwx}
  program :minus, do: {a - b, n - n.yzwx - 1}
  program :times, do: {a * b, n * n.yxwz}
  program :over, do: {a / (abs(b) + 1), div(n, n.yzwx ||| 1)}
  program :signed_over do
    i = ivec4(n)
    d = (i.yzwx &&& 7) + 1
    {vec4(div(i, -d)), uvec4(div(i, d))}
  end
  program :rests do
    i = ivec4(n)
    d = (i.yzwx &&& 7) - 9
    {vec4(rem(i, d)), uvec4(mod(i, d) + mod(i, -d) * 100) + rem(n, 10) * 10000}
  end
  # The quotient is never close to a whole number, because there the rule for a / b lets floor go either way.
  program :float_rests, do: {vec4(mod(clamp(a.x, -99.0, 99.0) + 0.3, 7.0), mod(clamp(a.y, -99.0, 99.0) + 0.3, -7.0), mod(-0.25, 1.0), mod(b.x + 0.1, 0.75)), n}
  program :signs, do: {-a, uvec4(-ivec4(n))}
  program :bitwise, do: {vec4(1.0), (n &&& n.yzwx) + (n ||| n.zwxy) + bxor(n, n.wxyz) + bnot(n)}
  program :shifts do
    by = n.yzwx &&& 31
    {vec4(ivec4(n) >>> by), (n <<< by) |> bxor(n >>> by) |> bxor(n >>> 3)}
  end
  program :compare, do: {select(a < b, a, b), uvec4(a < b) + uvec4(a <= b) * 2 + uvec4(a > b) * 4 + uvec4(a >= b) * 8}
  program :same do
    c = uvec4(equal(a, b)) + uvec4(not equal(n, n.yzwx)) * 2
    {select(equal(a, b), 1.0, 2.0), c + u32(a == b) * 4 + u32(n != n.yzwx) * 8 + u32(any(a > b)) * 16 + u32(all(a >= b)) * 32}
  end
  program :compare_whole do
    i = ivec4(n)
    {vec4(i < i.yzwx) + vec4(i >= i.yzwx) * 2, uvec4(n < n.yzwx) + uvec4(n <= n.yzwx) * 2 + uvec4(i > i.yzwx) * 4 + uvec4(i <= i.yzwx) * 8}
  end
  program :powers, do: {vec4(b.x ** 2, b.y ** 3, clamp(a.z, 0.5, 4.0) ** b.w, 2 ** 10), n * n * n}

  # --- branches ---
  program :ifs do
    x = if a.x < b.x and not (n.x == 0), do: a.x, else: b.x
    y = if a.y > 0 or b.y > 0 do
      z = a.y + b.y
      z + 1
    else
      if n.y in 1..100, do: 5.0, else: -5.0
    end
    {vec4(x, y, if(n.z > 5, do: 1, else: 2), 0), vec4(0) |> uvec4()}
  end
  program :conds do
    k = cond do
      n.x == 0 -> 1
      n.x > 0x7FFFFFFF and a.x > 0 -> 2
      a.x < -1 -> 3
      rem(n.y, 2) == 1 -> 4
      true -> 5
    end
    {vec4(f32(k)), uvec4(k)}
  end
  program :jumps do
    x = case n.x &&& 7 do
      0 -> a.x
      1 -> a.y
      2 -> a.z * 2
      7 -> 7.0
      _ -> -1.0
    end
    {vec4(x), uvec4(case i32(n.y) do -1 -> 1; 1 -> 2; 0 -> 3; _ -> 4 end)}
  end
  program :patterns do
    x = case {n.x &&& 3, a.x > 0} do
      {0, true} -> 1.0
      {k, false} when k > 1 -> f32(k)
      {1, _} -> b.x
      _ -> 9.0
    end
    {vec4(x), uvec4(grade(n.x), grade(n.y), grade(7), 0)}
  end
  defgpup grade(0), do: 10
  defgpup grade(k) when k < 100, do: k + 1
  defgpup grade(_), do: 1000
  # The part of an `and` or an `if` that does not run cannot go wrong.
  program :lazy do
    list = [1, 2, 4, 8]
    {vec4(if(n.x < 4, do: list[n.x], else: 0)), uvec4(u32(n.y < 4 and list[n.y] == 4), if(n.z != 0, do: div(1000, n.z), else: 0), 0, 0)}
  end

  # --- loops ---
  program :sums do
    end_at = n.x &&& 15
    {vec4(for(i <- 0..end_at, reduce: 0.0, do: (s -> s + f32(i) * 0.5))), uvec4(for i <- 0..(end_at - 1), reduce: 0 do s -> s * 3 + i end)}
  end
  program :down do
    s = for i <- i32(n.x &&& 15)..-3//-2, reduce: 0 do s -> s * 2 + i end
    {vec4(f32(s)), uvec4(u32(s))}
  end
  program :grids do
    s = for y <- 0..3, x <- 0..3, x != y, reduce: 0 do s -> s + x * 10 + y + i32(n.x &&& 3) end
    {vec4(f32(s)), uvec4(u32(s))}
  end
  program :halts do
    far = Enum.reduce_while(0..31, abs(a.x) + 100, fn _, x -> if x < 1, do: {:halt, x}, else: {:cont, x * 0.25} end)
    {steps, rest} = Enum.reduce_while(0..31, {0, n.y}, fn _, {k, v} -> if v == 0, do: {:halt, {k, v}}, else: {:cont, {k + 1, v >>> 1}} end)
    {vec4(far), uvec4(u32(steps), rest, 0, 0)}
  end
  program :arrays do
    list = for i <- 0..7, do: f32(i * i) + b.x
    {vec4(list[n.x &&& 7], list[n.y &&& 7], list[7], f32(length(list))), uvec4(for x <- [3, 5, 7], reduce: 1 do s -> s * x + i32(n.x &&& 1) end)}
  end
  program :empty do
    none = n.x &&& 1
    {vec4(for i <- 0..(none - 1), reduce: 3.0 do s -> s + f32(i) + 1 end), uvec4(for i <- none..0, reduce: 5 do s -> s + i + 1 end)}
  end
  # The last number of a type ends a loop, and does not start it again.
  program :last do
    {vec4(for(i <- u32(0xFFFFFFF0)..0xFFFFFFFF, reduce: 0.0, do: (s -> s + f32(i &&& 15)))), uvec4(for i <- (0xFFFFFFFF - (n.x &&& 7))..0xFFFFFFFF, reduce: 0 do s -> s + (i &&& 1) + 1 end)}
  end

  # --- structs, arrays and matrices ---
  program :structs do
    p = %Pair{one: a.xy, count: n.x}
    q = %{p | count: p.count + 1}
    %Pair{one: v} = p
    {vec4(q.one - v * 0.5, b.zw), uvec4(p.count, q.count, 0, 0)}
  end
  program :nested do
    box = %Box{pairs: [%Pair{one: a.xy, count: 1}, %Pair{one: b.xy, count: n.y}], turn: mat2(a.xy, b.xy), all: n.x}
    box = put_in(box.pairs[n.z &&& 1].one.y, 42.0)
    box = put_in(box.turn[1], vec2(7, 8))
    {vec4(box.pairs[0].one, box.pairs[1].one), uvec4(box.pairs[n.x &&& 1].count, box.all, 0, 0)} |> with_turn(box.turn)
  end
  defgpup with_turn(both, turn) do
    {x, n} = both
    {x + vec4(0, 0, 0, turn[1].y), n}
  end
  program :mat_vec do
    m = mat2(1.0, 2.0, 3.0, 4.0)
    {vec4(m * b.xy, b.zw * m), n}
  end
  program :mat_mat do
    m = mat2(b.xy, vec2(1.0, 2.0)) * mat2(3.0, 0.5, 0.25, 1.0)
    t = transpose(mat2x3(1.0, 2.0, 3.0, 4.0, 5.0, 6.0))
    {vec4(m[0], (m + m - mat2(1.0))[1]), uvec4(vec4(t[2], t[n.x &&& 1]))}
  end
  program :inverses do
    c = clamp(a, -1.0, 1.0)
    m = mat3(vec3(4.0, c.x, 0.5), vec3(c.y, 5.0, 1.0), vec3(1.0, c.z, 6.0))
    {vec4(inverse(m) * vec3(1.0, 2.0, 3.0), determinant(m)), uvec4(u32(round(determinant(mat4(2.0)))), u32(determinant(mat2(3.0, 1.0, 1.0, 2.0)) + 0.5), 0, 0)}
  end
  program :outers do
    m = outer_product(b.xyz, vec3(1.0, 2.0, 3.0)) * 0.5
    {vec4(m[n.x &&& 1], m[2].z) / 4, uvec4(0)}
  end

  # --- numbers of other sizes ---
  program :casts do
    c = clamp(a, -1.0e6, 1.0e6)
    {vec4(ivec4(n)) + vec4(n), uvec4(ivec4(c)) + uvec4(abs(c))}
  end
  program :small_whole do
    s = u8(n) + u8(3)
    t = i16(n) * i16(3)
    {vec4(i8(n)), uvec4(s) + uvec4(t) + uvec4(u16(n) >>> 4)}
  end
  program :large_whole do
    w = u64(n.x) * u64(n.y) + u64(n.z)
    i = i64(i32(n.x)) * i64(i32(n.w)) - 7
    {vec4(f32(w >>> 40), f32(i >>> 40), 0, 0), uvec4(u32(w), u32(w >>> 32), u32(u64(i)), u32(u64(i) >>> 32))}
  end
  program :doubles do
    d = f64(b.x) / f64(3.0) + f64(b.y) * f64(b.z)
    {vec4(f32(d), f32(sqrt(abs(d) + 1)), f32(floor(d)), f32(fract(d))), uvec4(u32(abs(d) * 100))}
  end
  program :halves do
    h = f16(clamp(a, -1000.0, 1000.0))
    {vec4(h * f16(2.0)), uvec4(u32(f16(0.5) + f16(b.x) > f16(1.0)))}
  end
  program :raw, do: {bitcast((n &&& 0x007FFFFF) ||| 0x3F800000, f32), bitcast(a, u32)}

  # --- parts of vectors ---
  program :swizzles, do: {a.wzyx + b.xxyy, uvec4(n.zx, n.yw).yxwz}
  program :parts do
    v = %{a | y: b.y}
    {vec4(v[n.x &&& 3], a[n.y &&& 3], v.y, put_in(b[n.z &&& 3], 9.0).x), uvec4(%{n | w: 1}.xyw, n[n.w &&& 3])}
  end

  # --- functions of numbers ---
  program :limits, do: {clamp(a, -1.0, 1.0) + min(b, 0.5) + max(b, -0.5) + saturate(b), min(n, n.yzwx) |> bxor(max(n, 5)) |> bxor(clamp(n, 3, 1000))}
  program :limits_whole do
    i = ivec4(n)
    {vec4(sign(i)) + sign(a) + abs(b), uvec4(min(i, i.yzwx)) |> bxor(uvec4(max(i, 5))) |> bxor(uvec4(clamp(i, -3, 1000))) |> bxor(uvec4(abs(i)))}
  end
  program :rounds, do: {vec4(floor(a.x), ceil(a.y), trunc(a.z), round(a.w)), uvec4(abs(vec4(round(b.x + 0.5), round(b.y - 0.5), floor(-abs(b.z)), ceil(b.w))))}
  program :fractions, do: {fract(vec4(a.x, b.yzw)), uvec4(fract(abs(b) * 0.25) * 4)}
  program :mixes, do: {vec4(mix(b.x, b.y, 0.25), smoothstep(-1.0, 3.0, b.z), step(b.x, b.y), fma(b.x, b.y, 10.0)), uvec4(mix(vec4(10), vec4(20), 0.5))}
  program :roots, do: {vec4(sqrt(abs(a.x)), inverse_sqrt(abs(a.y) + 1), sqrt(abs(b.z)), inverse_sqrt(abs(a.w) + 0.01)), uvec4(0)}
  program :exponents, do: {vec4(exp(clamp(a.x, -20.0, 20.0)), exp2(clamp(a.y, -20.0, 20.0)), exp(clamp(b.z, -20.0, 20.0)), pow(abs(b.x) + 0.5, 1.5)), uvec4(0)}
  program :logarithms, do: {vec4(log(abs(a.x) + 0.1), log2(abs(a.y) + 0.1), log(abs(b.z) + 1), log2(abs(b.w) + 1)), uvec4(0)}
  program :sines, do: {vec4(sin(clamp(a.x, -3.14, 3.14)), cos(clamp(a.y, -3.14, 3.14)), sin(clamp(b.x, -3.0, 3.0)), cos(clamp(b.z, -3.0, 3.0))), uvec4(0)}
  program :tangent, do: {tan(clamp(a, -1.0, 1.0)), uvec4(0)}
  program :arcs do
    c = clamp(a, -0.99, 0.99)
    {vec4(asin(c.xy), acos(c.zw)), uvec4(0)}
  end
  program :angles, do: {vec4(atan(clamp(a.xy, -1.0e6, 1.0e6)), atan2(b.x, abs(b.y) + 1), atan2(b.z, -abs(b.w) - 1)), uvec4(0)}
  program :hyperbolic do
    c = clamp(a, -1.0, 1.0)
    {vec4(sinh(c.x), cosh(c.y), tanh(c.z), tanh(c.w)), uvec4(0)}
  end
  program :areas do
    c = clamp(a, -3.0, 3.0)
    {vec4(asinh(c.x), acosh(abs(c.y) + 1.5), atanh(c.z * 0.3), asinh(c.w)), uvec4(0)}
  end
  program :degrees, do: {vec4(radians(b.xy), degrees(b.zw)), uvec4(0)}

  # --- geometry ---
  program :lengths, do: {vec4(length(b), distance(b.xy, b.zw), dot(abs(b), vec4(1, 2, 3, 4)), length(b.x)), uvec4(0)}
  program :directions do
    v = normalize(b.xyz + vec3(6, 7, 8))
    {vec4(v, 0) + vec4(reflect(vec3(1, -1, 0), v), 0), uvec4(cross(vec3(1, 0, 0), vec3(0, 1, 0)), 1)}
  end
  program :bends do
    v = normalize(vec2(abs(b.x) + 1, -2))
    {vec4(refract(v, vec2(0, 1), 0.75), face_forward(b.zw, v, vec2(0, 1))), uvec4(vec4(abs(refract(v, vec2(0, 1), 4.0)), 0, 0))}
  end

  # --- names, patterns and powers ---
  defgpu pair(x, n), do: %Pair{one: vec2(x), count: n}
  defgpu same(x, x), do: 1
  defgpu same(_, _), do: 0
  # The last line gives the whole right side, and not only what the pattern names.
  defgpu counted(x, n) do
    p = pair(x, n)
    %Pair{count: _} = p
  end
  defgpu above(n), do: u32(n) + 1
  program :names do
    x = 1.0
    first = x
    y = x = a.x
    second = if x == y, do: 1.0, else: 2.0
    z = case x = b.y do
      _ -> x + 1
    end
    w = if more = b.x > 1, do: f32(more), else: 7.0
    p = counted(a.w, n.x)
    {vec4(x, y, z, w * first * second) + vec4(p.one, 0, 0), uvec4(p.count, same(n.x, n.z), same(a.x, a.x), case {n.y, n.w} do {k, k} -> 5; {k, _} -> k end)}
  end
  # A base under 0 is right for each whole power, and not for the function.
  defgpu power_of_two(x), do: pow(x, 2.0)
  program :whole_powers do
    c = -abs(b) - 1
    {vec4(c.x ** 2.0, c.y ** -1, c.z ** 17, c.w ** -3.0) + c ** 0, n ** 2 + n ** 0}
  end
  program :long_state do
    {s, t, _, _, _, _, _, _, u, v} = for i <- 0..3, reduce: {0, 0, 0, 0, 0, 0, 0, 0, 0, 0} do
      {s, t, c, d, e, f, g, h, u, v} -> {s + n[i], t + s, c, d, e, f, g, h, u + clamp(a[i], -9.0, 9.0), v - i}
    end
    {vec4(u, v, 0, 0), uvec4(s, t, u32(n.x in [above(2), 7]), u32(n.y in [above(n.z), above(n.x), 0]))}
  end

  # --- bits ---
  program :bit_counts, do: {vec4(find_msb(ivec4(n))) + vec4(find_lsb(n)), uvec4(bit_count(n)) |> bxor(bit_reverse(n)) |> bxor(uvec4(find_msb(n)))}
  program :bit_parts do
    {vec4(bit_extract(ivec4(n), 4, 8)), bit_extract(n, n.x &&& 15, n.y &&& 15) |> bxor(bit_insert(n, n.yzwx, 8, 12)) |> bxor(bit_insert(n, n.yzwx, n.x &&& 15, n.y &&& 15))}
  end
  program :wide do
    {low, high} = mul_wide(n.xy, n.zw)
    {sum, more} = add_carry(n.x, n.y)
    {rest, less} = sub_borrow(n.x, n.y)
    {vec4(f32(more), f32(less), 0, 0), uvec4(low, high) + uvec4(sum, rest, 0, 0)}
  end
  program :splits do
    {part, whole} = modf(b)
    {small, power} = frexp(a)
    {part + whole * 10 + small, uvec4(power) + uvec4(ldexp(abs(b), 3))}
  end
  program :packs do
    # The middle between two steps can go up or down, so these numbers are never there.
    v = clamp(b, -1.0, 1.0) * 0.99
    {unpack_snorm4x8(n.x) + vec4(unpack_unorm2x16(n.y), unpack_snorm2x16(n.z)) + unpack_unorm4x8(n.w),
     uvec4(pack_snorm4x8(v), pack_unorm4x8(abs(v)), pack_snorm2x16(v.xy), pack_half2x16(vec2(0.5, -2.0)) + pack_unorm2x16(abs(v.zw)))}
  end
end
