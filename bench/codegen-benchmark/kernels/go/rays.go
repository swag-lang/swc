package main

import ("fmt"; "math")

const (Width = 800; Height = 600; Balls = 12)

type V struct{ x, y, z float64 }
type Ball struct { center V; radius float64; color V; shine float64 }
type Hit struct { index int; t float64 }

var balls [Balls]Ball

func add(a, b V) V { return V{a.x + b.x, a.y + b.y, a.z + b.z} }
func sub(a, b V) V { return V{a.x - b.x, a.y - b.y, a.z - b.z} }
func scale(a V, s float64) V { return V{a.x * s, a.y * s, a.z * s} }
func dot(a, b V) float64 { return a.x*b.x + a.y*b.y + a.z*b.z }
func unit(a V) V { return scale(a, 1.0/math.Sqrt(dot(a, a))) }
func trace(from, along V) Hit {
	hit := Hit{-1, 1e30}
	for i := range balls {
		ball := &balls[i]
		to := sub(ball.center, from)
		b := dot(to, along)
		d := b*b - dot(to, to) + ball.radius*ball.radius
		if d < 0 { continue }
		root := math.Sqrt(d)
		t := b - root
		if t < 1e-4 { t = b + root }
		if t >= 1e-4 && t < hit.t { hit.index = i; hit.t = t }
	}
	return hit
}
func shade(from, along V, depth int) V {
	hit := trace(from, along)
	if hit.index < 0 { k := 0.5 * (along.y + 1.0); return V{1.0 - 0.5*k, 1.0 - 0.3*k, 1.0} }
	ball := &balls[hit.index]
	light := unit(V{1.0, 2.0, -1.5})
	place := add(from, scale(along, hit.t))
	normal := scale(sub(place, ball.center), 1.0/ball.radius)
	lit := dot(normal, light)
	if lit < 0 || trace(place, light).index >= 0 { lit = 0 }
	color := scale(ball.color, 0.1+0.9*lit)
	if depth < 5 && ball.shine > 0 {
		away := sub(along, scale(normal, 2.0*dot(along, normal)))
		color = add(scale(color, 1.0-ball.shine), scale(shade(place, unit(away), depth+1), ball.shine))
	}
	return color
}
func level(c float64) int { if c >= 1.0 { return 255 }; return int(c * 255.0) }
func main() {
	for i := 0; i < Balls-1; i++ {
		balls[i] = Ball{V{float64(i%4)*1.5 - 2.2, float64(i/4)*1.2 - 0.6, 4.0 + float64(i%3)*1.1}, 0.6, V{0.3 + 0.2*float64(i%4), 0.9 - 0.2*float64(i%3), 0.4 + 0.1*float64(i%5)}, 0.15 * float64(i%5)}
	}
	balls[Balls-1] = Ball{V{0, -1001.2, 4}, 1000, V{0.7, 0.7, 0.6}, 0.2}
	sum := 0
	for y := 0; y < Height; y++ { for x := 0; x < Width; x++ { for s := 0; s < 4; s++ {
		px := (float64(x) + float64(s&1)*0.5 - Width/2) / Height
		py := (float64(Height/2-y) - float64(s>>1)*0.5) / Height
		c := shade(V{0, 0.3, -2}, unit(V{px, py, 1.0}), 0)
		sum += level(c.x) + level(c.y) + level(c.z)
	} } }
	fmt.Printf("%.0f\n", 10000.0 * float64(sum)/(Width*Height*12))
}
