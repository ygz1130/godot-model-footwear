shader_type spatial;
render_mode cull_disabled;

uniform bool shoe = true;
uniform vec4 leather : source_color = vec4(0.46, 0.22, 0.16, 1.0);
uniform vec4 knit : source_color = vec4(0.31, 0.54, 0.53, 1.0);
uniform vec4 trim : source_color = vec4(0.78, 0.72, 0.59, 1.0);

void fragment() {
	float height = UV.y;
	if (shoe) {
		float sole = 1.0 - smoothstep(0.104, 0.107, height);
		float stitch = smoothstep(0.110, 0.111, height) * (1.0 - smoothstep(0.112, 0.113, height));
		float top = smoothstep(0.141, 0.148, height);
		float tongue = 1.0 - smoothstep(0.023, 0.026, abs(UV2.x));
		vec3 upper = mix(leather.rgb, leather.rgb * 0.70, tongue * top);
		float instep = smoothstep(0.020, 0.027, UV2.y) * (1.0 - smoothstep(0.097, 0.103, UV2.y));
		float lace = 1.0 - smoothstep(0.06, 0.16, abs(fract((UV2.y + 0.28 * abs(UV2.x)) / 0.021) - 0.5));
		ALBEDO = mix(upper, trim.rgb, max(max(sole, stitch * 0.55), lace * top * tongue * instep));
		ROUGHNESS = 0.72;
	} else {
		float stripe = smoothstep(0.462, 0.464, height) * (1.0 - smoothstep(0.469, 0.471, height));
		float hem = smoothstep(0.477, 0.479, height);
		ALBEDO = mix(knit.rgb, trim.rgb, max(stripe, hem));
		ROUGHNESS = 0.97;
	}
}
