const defaults = {
  shards: 8,
  write_mb_s_per_shard: 18,
  dirty_percent: 65,
  checkpoint_interval_seconds: 30,
  disk_throughput_mb_s: 500,
  foreground_io_mb_s: 180,
  jitter_window_seconds: 24,
  latency_slo_ms: 80,
};

const metricConfig = {
  p99_ms: {
    title: "Request p99",
    format: (value) => `${Math.round(value)} ms`,
  },
  flush_queue_mb: {
    title: "Flush queue",
    format: (value) => `${Math.round(value).toLocaleString()} MB`,
  },
  flush_mb_s: {
    title: "Checkpoint flush rate",
    format: (value) => `${Math.round(value)} MB/s`,
  },
  checkpointing_shards: {
    title: "Shards flushing together",
    format: (value) => `${Math.round(value)}`,
  },
  wal_retained_mb: {
    title: "Retained WAL",
    format: (value) => `${Math.round(value).toLocaleString()} MB`,
  },
};

const colors = ["#ee543c", "#d89b24", "#225bd7", "#43a96d"];
const form = document.querySelector("#controls-form");
const status = document.querySelector("#simulation-status");
const strategyGrid = document.querySelector("#strategy-grid");
const strategyTemplate = document.querySelector("#strategy-template");
const chart = document.querySelector("#timeline-chart");
const legend = document.querySelector("#chart-legend");
const eventTape = document.querySelector("#event-tape");
let activeMetric = "p99_ms";
let latestResult = null;
let requestSequence = 0;
let debounceTimer = null;

function outputText(name, value) {
  const formats = {
    shards: value,
    write_mb_s_per_shard: `${value} MB/s`,
    dirty_percent: `${value}%`,
    checkpoint_interval_seconds: `${value} sec`,
    disk_throughput_mb_s: `${value} MB/s`,
    foreground_io_mb_s: `${value} MB/s`,
    jitter_window_seconds: `${value} sec`,
    latency_slo_ms: `${value} ms`,
  };
  return formats[name];
}

function constrainJitter() {
  const interval = Number(form.elements.checkpoint_interval_seconds.value);
  const jitter = form.elements.jitter_window_seconds;
  jitter.max = String(interval);
  if (Number(jitter.value) > interval) jitter.value = interval;
}

function syncOutputs() {
  constrainJitter();
  for (const input of form.elements) {
    if (!(input instanceof HTMLInputElement)) continue;
    const output = document.querySelector(`#${input.name}-output`);
    if (output) output.textContent = outputText(input.name, input.value);
  }
}

function params() {
  return new URLSearchParams(new FormData(form));
}

function formatTime(second) {
  const minutes = Math.floor(second / 60);
  return `${String(minutes).padStart(2, "0")}:${String(second % 60).padStart(2, "0")}`;
}

function formatMb(value) {
  if (value >= 1024) return `${(value / 1024).toFixed(1)} GB`;
  return `${Math.round(value).toLocaleString()} MB`;
}

function renderStrategies(strategies) {
  strategyGrid.replaceChildren();
  for (const strategy of strategies) {
    const card = strategyTemplate.content.firstElementChild.cloneNode(true);
    card.dataset.state = strategy.state;
    card.querySelector(".state b").textContent = strategy.state;
    card.querySelector(".eyebrow").textContent = strategy.eyebrow;
    card.querySelector("h3").textContent = strategy.label;
    card.querySelector(".strategy-copy").textContent = strategy.description;
    card.querySelector('[data-field="max_p99_ms"]').textContent =
      `${Math.round(strategy.max_p99_ms)} ms`;
    card.querySelector('[data-field="max_flush_queue_mb"]').textContent =
      formatMb(strategy.max_flush_queue_mb);
    card.querySelector('[data-field="seconds_over_slo"]').textContent =
      `${strategy.seconds_over_slo} sec`;
    card.querySelector(".strategy-note").textContent = strategy.note;
    strategyGrid.append(card);
  }
}

function svgElement(name, attributes = {}) {
  const element = document.createElementNS("http://www.w3.org/2000/svg", name);
  for (const [key, value] of Object.entries(attributes)) {
    element.setAttribute(key, value);
  }
  return element;
}

function renderChart(strategies) {
  const width = 970;
  const height = 390;
  const margin = { top: 38, right: 30, bottom: 47, left: 70 };
  const innerWidth = width - margin.left - margin.right;
  const innerHeight = height - margin.top - margin.bottom;
  const duration = latestResult.parameters.duration_seconds;
  const allValues = strategies.flatMap((strategy) =>
    strategy.timeline.map((point) => Number(point[activeMetric])),
  );
  let minValue = Math.min(0, ...allValues);
  let maxValue = Math.max(...allValues);
  if (maxValue === minValue) maxValue += 1;
  maxValue += (maxValue - minValue) * 0.08;

  const x = (second) => margin.left + (second / duration) * innerWidth;
  const y = (value) =>
    margin.top + innerHeight - ((value - minValue) / (maxValue - minValue)) * innerHeight;

  chart.replaceChildren();
  const interval = latestResult.parameters.checkpoint_interval_seconds;
  for (let second = interval; second <= duration; second += interval) {
    chart.append(
      svgElement("line", {
        class: "boundary-line",
        x1: x(second),
        x2: x(second),
        y1: margin.top,
        y2: margin.top + innerHeight,
      }),
    );
  }
  const boundaryLabel = svgElement("text", {
    class: "boundary-label",
    x: x(interval) + 5,
    y: margin.top + 12,
  });
  boundaryLabel.textContent = "shared boundary";
  chart.append(boundaryLabel);

  for (let index = 0; index <= 4; index += 1) {
    const value = minValue + ((maxValue - minValue) * index) / 4;
    const lineY = y(value);
    chart.append(
      svgElement("line", {
        class: "grid-line",
        x1: margin.left,
        x2: width - margin.right,
        y1: lineY,
        y2: lineY,
      }),
    );
    const label = svgElement("text", {
      class: "axis-label",
      x: margin.left - 10,
      y: lineY + 3,
      "text-anchor": "end",
    });
    label.textContent = metricConfig[activeMetric].format(value);
    chart.append(label);
  }

  for (let second = 0; second <= duration; second += 30) {
    const label = svgElement("text", {
      class: "axis-label",
      x: x(second),
      y: height - 18,
      "text-anchor": second === 0 ? "start" : second >= duration ? "end" : "middle",
    });
    label.textContent = formatTime(second);
    chart.append(label);
  }

  strategies.forEach((strategy, index) => {
    const points = strategy.timeline
      .map((point) => `${x(point.second).toFixed(1)},${y(point[activeMetric]).toFixed(1)}`)
      .join(" ");
    chart.append(
      svgElement("polyline", {
        class: "metric-line",
        points,
        stroke: colors[index],
      }),
    );
  });

  legend.replaceChildren();
  strategies.forEach((strategy, index) => {
    const item = document.createElement("span");
    const swatch = document.createElement("i");
    swatch.style.backgroundColor = colors[index];
    item.append(swatch, strategy.label);
    legend.append(item);
  });
}

function renderEvents(strategies) {
  const synchronized = strategies.find((strategy) => strategy.key === "synchronized");
  eventTape.replaceChildren();
  for (const event of synchronized.events.slice(0, 4)) {
    const item = document.createElement("li");
    const time = document.createElement("time");
    const message = document.createElement("span");
    time.textContent = `${formatTime(event.second)} / ${event.kind}`;
    message.textContent = event.message;
    item.append(time, message);
    eventTape.append(item);
  }
}

function render(result) {
  latestResult = result;
  const synchronized = result.strategies.find((strategy) => strategy.key === "synchronized");
  document.querySelector("#average-disk").textContent =
    `${synchronized.average_disk_util_percent.toFixed(1)}%`;
  document.querySelector("#peak-queue").textContent =
    formatMb(synchronized.max_flush_queue_mb);
  document.querySelector("#peak-p99").textContent =
    `${Math.round(synchronized.max_p99_ms)} ms`;
  document.querySelector("#rollup-disk").textContent =
    `${synchronized.average_disk_util_percent.toFixed(1)}%`;
  document.querySelector("#simultaneous-shards").textContent =
    `${synchronized.max_simultaneous_checkpoints}`;
  document.querySelector("#queue-added").textContent =
    formatMb(synchronized.max_flush_queue_mb);
  renderStrategies(result.strategies);
  renderChart(result.strategies);
  renderEvents(result.strategies);
}

async function simulate() {
  const sequence = ++requestSequence;
  status.textContent = "replaying checkpoints…";
  status.setAttribute("aria-busy", "true");
  try {
    const response = await fetch(`/api/simulate?${params()}`, {
      headers: { Accept: "application/json" },
    });
    if (!response.ok) throw new Error(`simulation returned ${response.status}`);
    const result = await response.json();
    if (sequence !== requestSequence) return;
    render(result);
    status.textContent = "deterministic run complete";
  } catch (error) {
    if (sequence !== requestSequence) return;
    status.textContent = "model unavailable";
    console.error(error);
  } finally {
    if (sequence === requestSequence) status.removeAttribute("aria-busy");
  }
}

function queueSimulation() {
  syncOutputs();
  window.clearTimeout(debounceTimer);
  debounceTimer = window.setTimeout(simulate, 120);
}

form.addEventListener("input", queueSimulation);
document.querySelector("#reset-button").addEventListener("click", () => {
  for (const [name, value] of Object.entries(defaults)) {
    form.elements[name].value = value;
  }
  queueSimulation();
});

for (const tab of document.querySelectorAll("[data-metric]")) {
  tab.addEventListener("click", () => {
    activeMetric = tab.dataset.metric;
    for (const sibling of document.querySelectorAll("[data-metric]")) {
      sibling.setAttribute("aria-selected", sibling === tab ? "true" : "false");
    }
    document.querySelector("#chart-title").textContent = metricConfig[activeMetric].title;
    if (latestResult) renderChart(latestResult.strategies);
  });
}

syncOutputs();
simulate();
