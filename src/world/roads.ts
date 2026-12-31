// Road network: city grid, highways, countryside and desert roads, the Sable Bridge,
// lane paths, traffic signals, GPS routing and A* pathfinding for AI.
import { BRIDGE, CITY, PINEHAVEN, RUSTWATER, TUNNEL, WORLD } from '../config';
import { angleDelta, clamp } from '../core/rng';
import { bayBridgeProjection, cityNodeExists, cityRoadHalf, cityXLine, cityZLine } from './layout';
import { terrainHeight } from './terrain';

export type RoadKind = 'street' | 'avenue' | 'highway' | 'rural' | 'town' | 'bridge' | 'dirt';

export interface RoadNode {
  id: number;
  x: number;
  z: number;
  cityI?: number;
  cityJ?: number;
  signal: boolean;
  degree: number;
}

export interface RoadEdge {
  id: number;
  a: number;
  b: number;
  width: number;
  kind: RoadKind;
  name: string;
  // Centre line of the edge from a to b.
  points: Array<{ x: number; z: number; y: number }>;
  length: number;
  axis: 0 | 1; // 0 = east-west, 1 = north-south
  speedLimit: number; // m/s for AI
  bridge: boolean;
  tunnel: boolean;
  laneOffset: number;
}

interface AdjEntry { edgeId: number; to: number; dir: 1 | -1 }

interface RoadSample { x: number; z: number; edgeId: number; half: number; t: number }

const KINDS_TRAFFIC: RoadKind[] = ['street', 'avenue', 'highway', 'town', 'bridge', 'rural'];

function ordinal(n: number): string {
  if (n % 100 >= 11 && n % 100 <= 13) return `${n}th`;
  switch (n % 10) {
    case 1: return `${n}st`;
    case 2: return `${n}nd`;
    case 3: return `${n}rd`;
    default: return `${n}th`;
  }
}

function cityHorizontalName(j: number): string {
  switch (j) {
    case 0: return 'Northern Highway';
    case 10: return 'Northgate Avenue';
    case 20: return 'Ember Avenue';
    case 30: return 'Meridian Avenue';
    case 40: return 'Harbor Avenue';
    case 45: return 'Docklands Boulevard';
    case CITY.lines: return 'Southline Road';
    default: return `${ordinal(j)} Street`;
  }
}

function cityVerticalName(i: number): string {
  switch (i) {
    case 0: return 'Westline Avenue';
    case 10: return 'Vesper Avenue';
    case 20: return 'Skyway Avenue';
    case 30: return 'Halcyon Avenue';
    case 40: return 'Marisol Avenue';
    case CITY.lines: return 'Frontier Highway';
    default: return `${ordinal(i)} Avenue`;
  }
}

function speedFor(kind: RoadKind): number {
  switch (kind) {
    case 'street': return 10.5;
    case 'avenue': return 15.5;
    case 'highway': return 23;
    case 'bridge': return 19;
    case 'rural': return 17;
    case 'town': return 8.5;
    case 'dirt': return 11;
  }
}

function laneOffsetFor(width: number, kind: RoadKind): number {
  if (kind === 'bridge') return 3.7;
  if (width <= 9.5) return 2.3;
  if (width <= 16) return 3.3;
  if (width <= 25) return 4.2;
  return 5.4;
}

function catmullRom(control: Array<{ x: number; z: number }>, maxSpacing: number): Array<{ x: number; z: number }> {
  if (control.length <= 2) {
    const out: Array<{ x: number; z: number }> = [{ ...control[0] }];
    if (control.length === 2) {
      const a = control[0];
      const b = control[1];
      const len = Math.hypot(b.x - a.x, b.z - a.z);
      const steps = Math.max(1, Math.ceil(len / maxSpacing));
      for (let s = 1; s <= steps; s++) {
        const t = s / steps;
        out.push({ x: a.x + (b.x - a.x) * t, z: a.z + (b.z - a.z) * t });
      }
    }
    return out;
  }
  const out: Array<{ x: number; z: number }> = [];
  const n = control.length;
  for (let i = 0; i < n - 1; i++) {
    const p0 = control[Math.max(0, i - 1)];
    const p1 = control[i];
    const p2 = control[i + 1];
    const p3 = control[Math.min(n - 1, i + 2)];
    const len = Math.hypot(p2.x - p1.x, p2.z - p1.z);
    const steps = Math.max(2, Math.ceil(len / maxSpacing));
    for (let s = i === 0 ? 0 : 1; s <= steps; s++) {
      const t = s / steps;
      const t2 = t * t;
      const t3 = t2 * t;
      // Catmull-Rom spline (uniform, tension 0.5); passes through every control point.
      const x = 0.5 * ((2 * p1.x) + (-p0.x + p2.x) * t + (2 * p0.x - 5 * p1.x + 4 * p2.x - p3.x) * t2 + (-p0.x + 3 * p1.x - 3 * p2.x + p3.x) * t3);
      const z = 0.5 * ((2 * p1.z) + (-p0.z + p2.z) * t + (2 * p0.z - 5 * p1.z + 4 * p2.z - p3.z) * t2 + (-p0.z + 3 * p1.z - 3 * p2.z + p3.z) * t3);
      out.push({ x, z });
    }
  }
  return out;
}

class MinHeap {
  private items: Array<{ id: number; f: number }> = [];
  push(id: number, f: number): void {
    const a = this.items;
    a.push({ id, f });
    let i = a.length - 1;
    while (i > 0) {
      const p = (i - 1) >> 1;
      if (a[p].f <= a[i].f) break;
      [a[p], a[i]] = [a[i], a[p]];
      i = p;
    }
  }
  pop(): { id: number; f: number } | undefined {
    const a = this.items;
    if (a.length === 0) return undefined;
    const top = a[0];
    const last = a.pop()!;
    if (a.length > 0) {
      a[0] = last;
      let i = 0;
      for (;;) {
        const l = i * 2 + 1;
        const r = l + 1;
        let m = i;
        if (l < a.length && a[l].f < a[m].f) m = l;
        if (r < a.length && a[r].f < a[m].f) m = r;
        if (m === i) break;
        [a[m], a[i]] = [a[i], a[m]];
        i = m;
      }
    }
    return top;
  }
  get size(): number { return this.items.length; }
}

export class RoadNetwork {
  nodes: RoadNode[] = [];
  edges: RoadEdge[] = [];
  adjacency: AdjEntry[][] = [];
  cityNodeId = new Map<string, number>();
  trafficEdges: RoadEdge[] = [];
  private laneCache = new Map<string, Array<{ x: number; z: number; y: number }>>();
  private samples: RoadSample[] = [];
  private sampleGrid = new Map<number, RoadSample[]>();
  private sampleBuilt = false;
  private nodeGrid = new Map<number, number[]>();
  readonly gridCell = 160;

  constructor() {
    this.build();
  }

  private addNode(x: number, z: number, extra?: Partial<RoadNode>): number {
    const id = this.nodes.length;
    const node: RoadNode = { id, x, z, signal: false, degree: 0, ...extra };
    this.nodes.push(node);
    this.adjacency.push([]);
    const gx = Math.floor((x + 5000) / this.gridCell);
    const gz = Math.floor((z + 5000) / this.gridCell);
    const key = gx * 10007 + gz;
    const cell = this.nodeGrid.get(key);
    if (cell) cell.push(id); else this.nodeGrid.set(key, [id]);
    return id;
  }

  private nearestNodeBrute(x: number, z: number, maxDist: number, prefer?: (n: RoadNode) => boolean): number {
    let best = -1;
    let bestD = maxDist * maxDist;
    for (const n of this.nodes) {
      if (prefer && !prefer(n)) continue;
      const dx = n.x - x;
      const dz = n.z - z;
      const d = dx * dx + dz * dz;
      if (d < bestD) { bestD = d; best = n.id; }
    }
    return best;
  }

  private getOrCreateNode(x: number, z: number, tol: number, extra?: Partial<RoadNode>): number {
    const existing = this.nearestNodeBrute(x, z, tol);
    if (existing >= 0) return existing;
    return this.addNode(x, z, extra);
  }

  private addEdgeRaw(a: number, b: number, width: number, kind: RoadKind, name: string,
    points: Array<{ x: number; z: number; y: number }>, flags: { bridge?: boolean; tunnel?: boolean } = {}): number | null {
    if (a === b) return null;
    // Avoid duplicate edges between the same two nodes.
    for (const adj of this.adjacency[a]) {
      if (adj.to === b) return adj.edgeId;
    }
    const na = this.nodes[a];
    const nb = this.nodes[b];
    const dx = nb.x - na.x;
    const dz = nb.z - na.z;
    const length = points.reduce((sum, p, i) => {
      if (i === 0) return 0;
      const q = points[i - 1];
      return sum + Math.hypot(p.x - q.x, p.z - q.z);
    }, 0) || Math.hypot(dx, dz);
    let axis: 0 | 1 = Math.abs(dx) >= Math.abs(dz) ? 0 : 1;
    if (points.length > 2) {
      const p0 = points[0];
      const p1 = points[1];
      const pN = points[points.length - 1];
      const ax = p1.x - p0.x;
      const az = p1.z - p0.z;
      const bx = pN.x - p0.x;
      const bz = pN.z - p0.z;
      axis = Math.abs(bx) >= Math.abs(bz) ? 0 : 1;
      if (Math.abs(bx) > 20 && Math.abs(bz) > 20 && Math.abs(bx) < 70 && Math.abs(bz) < 70) {
        axis = Math.abs(ax) >= Math.abs(az) ? 0 : 1;
      }
    }
    const id = this.edges.length;
    const edge: RoadEdge = {
      id, a, b, width, kind, name, points, length, axis,
      speedLimit: speedFor(kind), bridge: !!flags.bridge, tunnel: !!flags.tunnel,
      laneOffset: laneOffsetFor(width, kind),
    };
    this.edges.push(edge);
    this.adjacency[a].push({ edgeId: id, to: b, dir: 1 });
    this.adjacency[b].push({ edgeId: id, to: a, dir: -1 });
    na.degree++;
    nb.degree++;
    return id;
  }

  private addStraightEdge(a: number, b: number, width: number, kind: RoadKind, name: string,
    flags: { bridge?: boolean; tunnel?: boolean } = {}): number | null {
    const na = this.nodes[a];
    const nb = this.nodes[b];
    const pts: Array<{ x: number; z: number; y: number }> = [];
    const isBridge = !!flags.bridge;
    const isTunnel = !!flags.tunnel;
    if (isBridge) {
      pts.push({ x: na.x, z: na.z, y: BRIDGE.y }, { x: nb.x, z: nb.z, y: BRIDGE.y });
    } else {
      const len = Math.hypot(nb.x - na.x, nb.z - na.z);
      const steps = Math.max(1, Math.ceil(len / 40));
      for (let i = 0; i <= steps; i++) {
        const t = i / steps;
        const x = na.x + (nb.x - na.x) * t;
        const z = na.z + (nb.z - na.z) * t;
        pts.push({ x, z, y: isTunnel ? 0.05 : terrainHeight(x, z) + 0.05 });
      }
    }
    return this.addEdgeRaw(a, b, width, kind, name, pts, flags);
  }

  // Adds a curved road through control points. Returns the edge ids that were created.
  addPolyline(control: Array<{ x: number; z: number }>, width: number, kind: RoadKind, name: string,
    flags: { bridge?: boolean; tunnel?: boolean } = {}, maxSpacing = 26): number[] {
    const pts = catmullRom(control, maxSpacing);
    const created: number[] = [];
    let prevNode = this.getOrCreateNode(pts[0].x, pts[0].z, 34);
    let prevX = this.nodes[prevNode].x;
    let prevZ = this.nodes[prevNode].z;
    for (let i = 1; i < pts.length; i++) {
      const isLast = i === pts.length - 1;
      const p = pts[i];
      const nodeId = this.getOrCreateNode(p.x, p.z, isLast ? 34 : 11);
      const nx = this.nodes[nodeId].x;
      const nz = this.nodes[nodeId].z;
      if (nodeId !== prevNode) {
        const eid = this.addStraightEdge(prevNode, nodeId, width, kind, name, flags);
        if (eid !== null) created.push(eid);
      }
      prevNode = nodeId;
      prevX = nx;
      prevZ = nz;
    }
    void prevX; void prevZ;
    return created;
  }

  private makeGrid(xs: number[], zs: number[], mainZ: number, roadHalf: number, mainHalf: number, name: string): Map<string, number> {
    const map = new Map<string, number>();
    for (let ix = 0; ix < xs.length; ix++) {
      for (let iz = 0; iz < zs.length; iz++) {
        const id = this.addNode(xs[ix], zs[iz]);
        map.set(`${ix},${iz}`, id);
      }
    }
    const widthX = (iz: number) => (zs[iz] === mainZ ? mainHalf * 2 : roadHalf * 2);
    for (let iz = 0; iz < zs.length; iz++) {
      for (let ix = 0; ix < xs.length - 1; ix++) {
        const a = map.get(`${ix},${iz}`)!;
        const b = map.get(`${ix + 1},${iz}`)!;
        const mainKind: RoadKind = widthX(iz) >= 16 ? 'highway' : 'town';
        this.addStraightEdge(a, b, widthX(iz), mainKind, zs[iz] === mainZ ? `${name} Main Street` : `${name} ${ordinal(iz + 1)} Street`);
      }
    }
    for (let ix = 0; ix < xs.length; ix++) {
      for (let iz = 0; iz < zs.length - 1; iz++) {
        const a = map.get(`${ix},${iz}`)!;
        const b = map.get(`${ix},${iz + 1}`)!;
        this.addStraightEdge(a, b, roadHalf * 2, 'town', `${name} ${['Alder', 'Birch', 'Cedar', 'Dock', 'Ember', 'Foundry'][ix % 6]} Lane`);
      }
    }
    return map;
  }

  private build(): void {
    // --- 1. City grid ---------------------------------------------------------
    for (let i = 0; i <= CITY.lines; i++) {
      for (let j = 0; j <= CITY.lines; j++) {
        if (!cityNodeExists(i, j)) continue;
        const signal = (i % CITY.avenueEvery === 0 || i === CITY.lines) &&
          (j % CITY.avenueEvery === 0 || j === 0);
        const id = this.addNode(cityXLine(i), cityZLine(j), { cityI: i, cityJ: j, signal });
        this.cityNodeId.set(`${i},${j}`, id);
      }
    }
    // East-west lines (fixed j)
    for (let j = 0; j <= CITY.lines; j++) {
      const width = cityRoadHalf(j, 'z') * 2;
      const kind: RoadKind = j === 0 ? 'highway' : j % CITY.avenueEvery === 0 ? 'avenue' : 'street';
      const name = cityHorizontalName(j);
      for (let i = 0; i < CITY.lines; i++) {
        const a = this.cityNodeId.get(`${i},${j}`);
        const b = this.cityNodeId.get(`${i + 1},${j}`);
        if (a === undefined || b === undefined) continue;
        this.addStraightEdge(a, b, width, kind, name);
      }
    }
    // North-south lines (fixed i)
    for (let i = 0; i <= CITY.lines; i++) {
      const width = cityRoadHalf(i, 'x') * 2;
      const kind: RoadKind = i === CITY.lines ? 'highway' : i % CITY.avenueEvery === 0 ? 'avenue' : 'street';
      const name = cityVerticalName(i);
      for (let j = 0; j < CITY.lines; j++) {
        const a = this.cityNodeId.get(`${i},${j}`);
        const b = this.cityNodeId.get(`${i},${j + 1}`);
        if (a === undefined || b === undefined) continue;
        // The Frontier Highway is wider at the border and becomes a 24 m road in the desert.
        const w = i === CITY.lines ? 28 : width;
        this.addStraightEdge(a, b, w, kind, name);
      }
    }

    // --- 2. Towns -------------------------------------------------------------
    const rustNodes = this.makeGrid(RUSTWATER.xs, RUSTWATER.zs, RUSTWATER.mainZ, RUSTWATER.roadHalf, RUSTWATER.mainHalf, 'Rustwater');
    const pineNodes = this.makeGrid(PINEHAVEN.xs, PINEHAVEN.zs, PINEHAVEN.mainZ, PINEHAVEN.roadHalf, PINEHAVEN.mainHalf, 'Pinehaven');

    // --- 3. Highways ----------------------------------------------------------
    const skyX = cityXLine(10);
    // Skyway Avenue continues north from the city as a 24 m highway up to the world edge.
    const skyStart = this.cityNodeId.get('10,0')!;
    this.addPolyline([{ x: skyX, z: CITY.minZ }, { x: skyX, z: CITY.minZ - 500 }, { x: skyX, z: -WORLD.half }], 24, 'highway', 'Skyway', {}, 50);
    void skyStart;

    // Frontier Highway continues north from the north-east corner of the city.
    this.addPolyline([{ x: CITY.maxX, z: CITY.minZ }, { x: CITY.maxX, z: -WORLD.half }], 28, 'highway', 'Frontier Highway', {}, 50);

    // Northern Highway continues east across the whole desert.
    this.addPolyline([{ x: CITY.maxX, z: CITY.minZ }, { x: WORLD.half, z: CITY.minZ }], 28, 'highway', 'Northern Highway', {}, 50);

    const rwX0 = RUSTWATER.xs[0], rwX1 = RUSTWATER.xs[RUSTWATER.xs.length - 1];
    const quarryX = rwX1 + 800;
    // Ember Avenue leaves the city eastward, bends north across the desert and becomes Ember Highway into Rustwater.
    this.addPolyline([
      { x: CITY.maxX, z: cityZLine(20) }, { x: 2000, z: 1800 }, { x: 2600, z: 1500 }, { x: rwX0, z: RUSTWATER.mainZ },
    ], 24, 'highway', 'Ember Highway', {}, 60);
    this.addPolyline([{ x: rwX1, z: RUSTWATER.mainZ }, { x: quarryX, z: RUSTWATER.mainZ }, { x: WORLD.half, z: RUSTWATER.mainZ }], 24, 'highway', 'Ember Highway', {}, 50);

    // Quarry Road from Northern Highway down to the southern desert edge.
    this.addPolyline([{ x: quarryX, z: CITY.minZ }, { x: quarryX, z: 800 }, { x: quarryX, z: 1300 }, { x: quarryX, z: RUSTWATER.mainZ }], 14, 'rural', 'Quarry Road', {}, 50);
    this.addPolyline([{ x: quarryX, z: RUSTWATER.mainZ }, { x: quarryX, z: 2100 }, { x: quarryX, z: 2500 }, { x: quarryX, z: 6900 }], 14, 'rural', 'Quarry Road', {}, 50);

    // Access roads to the airstrip and the refinery.
    this.addPolyline([{ x: quarryX, z: 800 }, { x: 4645, z: 800 }], 9, 'rural', 'Airstrip Access Road', {}, 80);
    this.addPolyline([{ x: quarryX, z: 2500 }, { x: 4585, z: 2500 }], 9, 'rural', 'Refinery Access Road', {}, 90);

    // Dust Cutoff links Rustwater's south-east corner with Quarry Road.
    this.addPolyline([{ x: rwX1 - 120, z: RUSTWATER.zs[RUSTWATER.zs.length - 1] }, { x: rwX1 + 180, z: 1800 }, { x: rwX1 + 480, z: 1950 }, { x: rwX1 + 660, z: 2050 }, { x: quarryX, z: 2100 }], 8, 'rural', 'Dust Cutoff', {}, 40);

    // Connector between Frontier Highway and Pinehaven Main Street.
    const pineX1 = PINEHAVEN.xs[PINEHAVEN.xs.length - 1];
    this.addPolyline([{ x: CITY.maxX, z: PINEHAVEN.mainZ }, { x: pineX1, z: PINEHAVEN.mainZ }], 12, 'rural', 'Pinehaven Connector', {}, 80);

    // --- 4. Sable Bridge and Route 6 -----------------------------------------
    const bridgeA = this.addNode(BRIDGE.ax, BRIDGE.az);
    const bridgeB = this.addNode(BRIDGE.bx, BRIDGE.bz);
    this.addStraightEdge(bridgeA, bridgeB, BRIDGE.width, 'bridge', 'Sable Bridge', { bridge: true });

    this.addPolyline([
      { x: skyX, z: CITY.minZ - 700 }, { x: -4400, z: -2400 }, { x: -3600, z: -2520 }, { x: -2800, z: -2580 }, { x: BRIDGE.ax, z: BRIDGE.az },
    ], 12, 'rural', 'Sable Scenic Route', {}, 24);
    this.addPolyline([
      { x: BRIDGE.bx, z: BRIDGE.bz }, { x: -110, z: -3150 }, { x: 145, z: -2840 }, { x: 400, z: -2700 }, { x: PINEHAVEN.xs[0], z: PINEHAVEN.mainZ },
    ], 12, 'rural', 'Sable Scenic Route', {}, 24);

    // Old Mill Road climbs to the overlook above the lake.
    this.addPolyline([
      { x: 950, z: -2700 }, { x: 820, z: -3350 }, { x: 420, z: -3820 }, { x: -250, z: -4080 }, { x: -900, z: -4220 }, { x: -1500, z: -4300 },
    ], 8, 'rural', 'Old Mill Road', {}, 30);

    // Mark tunnel edges along Frontier Highway.
    for (const e of this.edges) {
      if (e.kind === 'highway' || e.kind === 'rural') {
        const mx = (e.points[0].x + e.points[e.points.length - 1].x) / 2;
        const mz = (e.points[0].z + e.points[e.points.length - 1].z) / 2;
        if (Math.abs(mx - TUNNEL.x) < 16 && mz > TUNNEL.minZ && mz < TUNNEL.maxZ) e.tunnel = true;
      }
    }

    this.trafficEdges = this.edges.filter((e) => KINDS_TRAFFIC.includes(e.kind));
    void rustNodes; void pineNodes;
  }

  // --- Query helpers ---------------------------------------------------------

  node(id: number): RoadNode { return this.nodes[id]; }
  edge(id: number): RoadEdge { return this.edges[id]; }

  outgoing(nodeId: number): AdjEntry[] { return this.adjacency[nodeId] || []; }

  nearestNode(x: number, z: number, filter?: (n: RoadNode) => boolean): number {
    // Fast grid query, then fall back to brute force if needed.
    const gx = Math.floor((x + 5000) / this.gridCell);
    const gz = Math.floor((z + 5000) / this.gridCell);
    let best = -1;
    let bestD = Infinity;
    for (let ox = -1; ox <= 1; ox++) {
      for (let oz = -1; oz <= 1; oz++) {
        const cell = this.nodeGrid.get((gx + ox) * 10007 + (gz + oz));
        if (!cell) continue;
        for (const id of cell) {
          const n = this.nodes[id];
          if (filter && !filter(n)) continue;
          const d = (n.x - x) ** 2 + (n.z - z) ** 2;
          if (d < bestD) { bestD = d; best = id; }
        }
      }
    }
    if (best < 0) return this.nearestNodeBrute(x, z, 1e9, filter);
    return best;
  }

  nearestTrafficNode(x: number, z: number, filter?: (n: RoadNode) => boolean): number {
    return this.nearestNode(x, z, (n) => n.degree >= 2 && (!filter || filter(n)));
  }

  // Lane path for an edge in a direction (dir=1 a->b, dir=-1 b->a).
  lanePoints(edgeId: number, dir: 1 | -1): Array<{ x: number; z: number; y: number }> {
    const key = `${edgeId}:${dir}`;
    const cached = this.laneCache.get(key);
    if (cached) return cached;
    const e = this.edges[edgeId];
    const pts = dir === 1 ? e.points : [...e.points].reverse();
    const out: Array<{ x: number; z: number; y: number }> = [];
    for (let i = 0; i < pts.length; i++) {
      const p = pts[i];
      const prev = pts[Math.max(0, i - 1)];
      const next = pts[Math.min(pts.length - 1, i + 1)];
      let dx = next.x - prev.x;
      let dz = next.z - prev.z;
      const len = Math.hypot(dx, dz) || 1;
      dx /= len; dz /= len;
      // Right-hand traffic: right vector is (-dz, dx).
      const rx = -dz;
      const rz = dx;
      const x = p.x + rx * e.laneOffset;
      const z = p.z + rz * e.laneOffset;
      let y: number;
      if (e.bridge) y = BRIDGE.y;
      else {
        const b = bayBridgeProjection(x, z);
        if (b.along > -5 && b.along < b.length + 5 && Math.abs(b.lateral) < BRIDGE.width / 2) y = BRIDGE.y;
        else y = terrainHeight(x, z) + 0.06;
      }
      out.push({ x, z, y });
    }
    // Remove near-duplicate adjacent points
    const clean: Array<{ x: number; z: number; y: number }> = [];
    for (const p of out) {
      const q = clean[clean.length - 1];
      if (!q || Math.hypot(p.x - q.x, p.z - q.z) > 0.6) clean.push(p);
    }
    if (clean.length === 1) clean.push({ ...clean[0] });
    this.laneCache.set(key, clean);
    return clean;
  }

  // Choose the next edge when an AI vehicle reaches a node.
  chooseNextEdge(nodeId: number, prevEdgeId: number, incomingDir: 1 | -1, rand: number): { edgeId: number; dir: 1 | -1 } | null {
    const prev = this.edges[prevEdgeId];
    const choices: Array<{ edgeId: number; dir: 1 | -1; weight: number }> = [];
    const forward = incomingDir === 1
      ? { x: prev.points[prev.points.length - 1].x - prev.points[Math.max(0, prev.points.length - 2)].x, z: prev.points[prev.points.length - 1].z - prev.points[Math.max(0, prev.points.length - 2)].z }
      : { x: prev.points[0].x - prev.points[1].x, z: prev.points[0].z - prev.points[1].z };
    let total = 0;
    for (const adj of this.adjacency[nodeId]) {
      if (adj.edgeId === prevEdgeId) continue;
      const e = this.edges[adj.edgeId];
      const lane = this.lanePoints(adj.edgeId, adj.dir);
      const tx = lane[1].x - lane[0].x;
      const tz = lane[1].z - lane[0].z;
      const dot = (tx * forward.x + tz * forward.z) / ((Math.hypot(tx, tz) || 1) * (Math.hypot(forward.x, forward.z) || 1));
      // Prefer going straight, allow turns, avoid U-turns unless this is a dead end.
      let weight = dot > 0.6 ? 3.2 : dot > -0.2 ? 1.3 : 0.18;
      if (!KINDS_TRAFFIC.includes(e.kind)) weight *= 0.05;
      choices.push({ edgeId: adj.edgeId, dir: adj.dir, weight });
      total += weight;
    }
    if (choices.length === 0) {
      for (const adj of this.adjacency[nodeId]) {
        if (adj.edgeId !== prevEdgeId) choices.push({ edgeId: adj.edgeId, dir: adj.dir, weight: 1 });
      }
      total = choices.reduce((s, c) => s + c.weight, 0);
    }
    if (choices.length === 0) return null;
    let r = rand * total;
    for (const c of choices) {
      r -= c.weight;
      if (r <= 0) return { edgeId: c.edgeId, dir: c.dir };
    }
    const last = choices[choices.length - 1];
    return { edgeId: last.edgeId, dir: last.dir };
  }

  // Traffic lights are only at major city avenue intersections.
  signalGreen(node: RoadNode, axis: 0 | 1, timeSec: number): boolean {
    if (!node.signal) return true;
    const t = ((timeSec % 16) + 16) % 16;
    // 0-6.5 E-W green, 6.5-8 E-W yellow, 8-14.5 N-S green, 14.5-16 N-S yellow.
    const phase = axis === 0 ? 0 : 8;
    const local = (t - phase + 16) % 16;
    return local < 6.5;
  }

  signalColor(node: RoadNode, axis: 0 | 1, timeSec: number): 'green' | 'yellow' | 'red' {
    if (!node.signal) return 'green';
    const t = ((timeSec % 16) + 16) % 16;
    const phase = axis === 0 ? 0 : 8;
    const local = (t - phase + 16) % 16;
    if (local < 6.5) return 'green';
    if (local < 8) return 'yellow';
    return 'red';
  }

  // A* route between two nodes. Returns ordered edge steps, or null when unreachable.
  findRoute(from: number, to: number): Array<{ edgeId: number; dir: 1 | -1 }> | null {
    if (from === to) return [];
    const n = this.nodes.length;
    const dist = new Float32Array(n).fill(Infinity);
    const prevNode = new Int32Array(n).fill(-1);
    const prevEdge = new Int32Array(n).fill(-1);
    const prevDir = new Int8Array(n).fill(1);
    const closed = new Uint8Array(n);
    const open = new MinHeap();
    const tx = this.nodes[to].x;
    const tz = this.nodes[to].z;
    const h = (id: number) => Math.hypot(this.nodes[id].x - tx, this.nodes[id].z - tz);
    dist[from] = 0;
    open.push(from, h(from));
    while (open.size > 0) {
      const cur = open.pop()!;
      if (closed[cur.id]) continue;
      closed[cur.id] = 1;
      if (cur.id === to) break;
      for (const adj of this.adjacency[cur.id]) {
        if (closed[adj.to]) continue;
        const e = this.edges[adj.edgeId];
        // Slight preference for larger roads, never route AI over non-traffic tiny tracks unless required.
        let cost = e.length;
        if (e.kind === 'street') cost *= 1.08;
        if (e.kind === 'town') cost *= 1.2;
        if (e.kind === 'dirt') cost *= 1.3;
        const nd = dist[cur.id] + cost;
        if (nd < dist[adj.to]) {
          dist[adj.to] = nd;
          prevNode[adj.to] = cur.id;
          prevEdge[adj.to] = adj.edgeId;
          prevDir[adj.to] = adj.dir;
          open.push(adj.to, nd + h(adj.to));
        }
      }
    }
    if (prevNode[to] === -1) return null;
    const steps: Array<{ edgeId: number; dir: 1 | -1 }> = [];
    let cur = to;
    while (cur !== from) {
      steps.push({ edgeId: prevEdge[cur], dir: prevDir[cur] as 1 | -1 });
      cur = prevNode[cur];
    }
    steps.reverse();
    return steps;
  }

  // GPS path from a point to a point. Optionally keep lane offsets for AI driving.
  findPointRoute(x: number, z: number, tx: number, tz: number, useLanes = false): { points: Array<{ x: number; z: number }>; nodeCount: number } | null {
    const fromNode = this.nearestNode(x, z);
    const toNode = this.nearestNode(tx, tz);
    const steps = this.findRoute(fromNode, toNode);
    if (!steps) return null;
    const pts: Array<{ x: number; z: number }> = [];
    for (const s of steps) {
      const lane = useLanes ? this.lanePoints(s.edgeId, s.dir) : (s.dir === 1 ? this.edges[s.edgeId].points : [...this.edges[s.edgeId].points].reverse());
      for (const p of lane) {
        const last = pts[pts.length - 1];
        if (!last || Math.hypot(p.x - last.x, p.z - last.z) > 0.4) pts.push({ x: p.x, z: p.z });
      }
    }
    // Add the actual destination.
    const last = pts[pts.length - 1];
    if (!last || Math.hypot(tx - last.x, tz - last.z) > 1.5) pts.push({ x: tx, z: tz });
    return { points: pts, nodeCount: steps.length };
  }

  // Build the spatial samples used by road queries and scatter avoidance.
  private buildSamples(): void {
    if (this.sampleBuilt) return;
    this.sampleBuilt = true;
    for (const e of this.edges) {
      const len = e.length;
      const steps = Math.max(1, Math.ceil(len / 10));
      for (let s = 0; s <= steps; s++) {
        const t = s / steps;
        const fi = t * (e.points.length - 1);
        const i0 = Math.floor(fi);
        const i1 = Math.min(e.points.length - 1, i0 + 1);
        const f = fi - i0;
        const x = e.points[i0].x + (e.points[i1].x - e.points[i0].x) * f;
        const z = e.points[i0].z + (e.points[i1].z - e.points[i0].z) * f;
        const sample: RoadSample = { x, z, edgeId: e.id, half: e.width / 2, t };
        this.samples.push(sample);
        const gx = Math.floor((x + 5000) / 40);
        const gz = Math.floor((z + 5000) / 40);
        const key = gx * 10007 + gz;
        const cell = this.sampleGrid.get(key);
        if (cell) cell.push(sample); else this.sampleGrid.set(key, [sample]);
      }
    }
  }

  // True if within `extra` metres of a road edge (used for avoiding trees on tarmac).
  isNearRoad(x: number, z: number, extra = 2): boolean {
    this.buildSamples();
    const gx = Math.floor((x + 5000) / 40);
    const gz = Math.floor((z + 5000) / 40);
    for (let ox = -1; ox <= 1; ox++) {
      for (let oz = -1; oz <= 1; oz++) {
        const cell = this.sampleGrid.get((gx + ox) * 10007 + (gz + oz));
        if (!cell) continue;
        for (const s of cell) {
          const lim = s.half + extra;
          if (Math.abs(s.x - x) <= lim + 5 && Math.abs(s.z - z) <= lim + 5) {
            if ((s.x - x) ** 2 + (s.z - z) ** 2 <= (lim + 5) ** 2) return true;
          }
        }
      }
    }
    return false;
  }

  nearestRoadInfo(x: number, z: number, maxExtra = 14): { edge: RoadEdge; distance: number } | null {
    this.buildSamples();
    const gx = Math.floor((x + 5000) / 40);
    const gz = Math.floor((z + 5000) / 40);
    let best: RoadSample | null = null;
    let bestD = Infinity;
    for (let ox = -1; ox <= 1; ox++) {
      for (let oz = -1; oz <= 1; oz++) {
        const cell = this.sampleGrid.get((gx + ox) * 10007 + (gz + oz));
        if (!cell) continue;
        for (const s of cell) {
          if (s.half + maxExtra < 6) continue;
          const d = Math.hypot(s.x - x, s.z - z);
          if (d < bestD) { bestD = d; best = s; }
        }
      }
    }
    // Check a wider area for big roads.
    if (!best || bestD > best.half + maxExtra + 5) {
      for (const s of this.samples) {
        const d = Math.hypot(s.x - x, s.z - z);
        if (d < sizeCutoff(s.half + maxExtra) && d < bestD) { bestD = d; best = s; }
      }
    }
    if (!best) return null;
    const edge = this.edges[best.edgeId];
    const distToCenter = Math.max(0, bestD - 4); // samples are 10 m apart, conservative
    if (bestD > edge.width / 2 + maxExtra + 6) return null;
    return { edge, distance: distToCenter };
  }

  // Sample points near a location, used for dispatching units.
  edgesNear(x: number, z: number, minDist: number, maxDist: number, filter?: (e: RoadEdge) => boolean): RoadEdge[] {
    const out: RoadEdge[] = [];
    const min2 = minDist * minDist;
    const max2 = maxDist * maxDist;
    for (const e of this.trafficEdges) {
      if (filter && !filter(e)) continue;
      const m = e.points[Math.floor(e.points.length / 2)];
      const d = (m.x - x) ** 2 + (m.z - z) ** 2;
      if (d >= min2 && d <= max2) out.push(e);
    }
    return out;
  }

  // Helper for spawn points: returns a pose on the lane of an edge.
  lanePose(edgeId: number, dir: 1 | -1, t = 0.5): { x: number; z: number; heading: number; y: number } {
    const lane = this.lanePoints(edgeId, dir);
    const p = lane[Math.min(lane.length - 1, Math.max(0, Math.round(t * (lane.length - 1))))];
    const q = lane[Math.min(lane.length - 1, Math.max(0, Math.round(t * (lane.length - 1)) + 1))];
    const r = lane[Math.max(0, Math.min(lane.length - 1, Math.round(t * (lane.length - 1))) - 1)];
    const ax = (q.x - p.x) || (p.x - r.x);
    const az = (q.z - p.z) || (p.z - r.z);
    return { x: p.x, z: p.z, heading: Math.atan2(ax, az), y: p.y };
  }
}

function sizeCutoff(v: number): number {
  return v + 8;
}

export const ROADS = new RoadNetwork();

export function headingTo(x: number, z: number, tx: number, tz: number): number {
  return Math.atan2(tx - x, tz - z);
}

export function headingDiff(a: number, b: number): number {
  return angleDelta(a, b);
}

export function clampToLaneSpeed(v: number, limit: number): number {
  return clamp(v, -limit, limit);
}

export { WORLD };
