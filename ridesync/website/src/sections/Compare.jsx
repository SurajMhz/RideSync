// The table that compares RideSync with an intercom. Edit "rows" to change it.

import { Check, Minus } from "lucide-react";

const options = ["RideSync", "Intercom music sharing", "Everyone presses play"];
const rows = [
  ["Same song at the same moment", ["Whole group", "Usually one other rider", "Soon drifts apart"]],
  ["Extra hardware", ["None, just your earphones", "A compatible headset for each rider", "None"]],
  ["Riders per group", ["Up to 8", "Often 2 for music", "Any"]],
  ["Works without phone signal", [true, true, true]],
  ["One person controls the music", [true, false, false]],
  ["Cost", ["Free during the beta", "Headset purchase", "Free"]],
];

function Cell({ value }) {
  if (value === true) return <><Check size={20} aria-hidden="true" className="compare-yes" /><span className="visually-hidden">Yes</span></>;
  if (value === false) return <><Minus size={20} aria-hidden="true" className="compare-no" /><span className="visually-hidden">No</span></>;
  return value;
}

export function Compare() {
  return (
    <section id="compare" className="container compare" aria-labelledby="compare-title">
      <h2 id="compare-title">Why not just use an intercom?</h2>
      <p className="compare-intro">Intercoms are great for talking. For a whole group listening to the same music, RideSync is simpler.</p>
      <p className="compare-hint" aria-hidden="true">Swipe to compare →</p>
      <div className="compare-scroll" role="region" aria-labelledby="compare-title" tabIndex={0}>
        <table>
          <thead>
            <tr>
              <td />
              {options.map((name, index) => <th key={name} scope="col" className={index === 0 ? "compare-us" : undefined}>{name}</th>)}
            </tr>
          </thead>
          <tbody>
            {rows.map(([label, values]) => (
              <tr key={label}>
                <th scope="row">{label}</th>
                {values.map((value, index) => (
                  <td key={index} className={index === 0 ? "compare-us" : undefined}><Cell value={value} /></td>
                ))}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <small className="compare-note">Intercom features vary by brand and model. Check your headset’s manual for its music sharing limits.</small>
    </section>
  );
}
