
import "./io";

[shader("vertex")]
VSOutput main(VSInput input) {
    VSOutput output;
    output.position = float4(input.position, 0.0, 1.0);
    output.uv = float2(input.position.x * 0.5 + 0.5, 0.5 - input.position.y * 0.5);
    return output;
}
